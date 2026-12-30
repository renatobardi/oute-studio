"""Cliente mínimo do SurrealDB (HTTP `/rpc`, python3 stdlib) para o estado derivado (ADR-08 §3, #187).

Uma chamada = uma transação (`BEGIN … COMMIT`), com os valores sempre em variáveis (nunca interpolados no texto).
Qualquer erro (conexão, HTTP, statement com `ERR`) levanta SurrealError: a requisição volta 503 e o DuckDB faz
rollback (os dois bancos juntos ou nenhum).

Dois jeitos de entrar (`AGENT_STUDIO_SURREAL_AUTH`): `root`, o padrão, do SurrealDB que só serve ao studio; e `database`, do
banco compartilhado: o usuário existe só dentro do nosso banco, que quem cuida da plataforma já criou.
"""
import base64
import json
import os
import urllib.request


class SurrealError(RuntimeError):
    pass


class Surreal:
    def __init__(self, url, user, password, ns="oute", db="studio", timeout=5.0, database_user=False):
        self.url = url.rstrip("/") + "/rpc"
        self.ns, self.db, self.timeout = ns, db, timeout
        self.auth = "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()
        # o usuário de banco não pode criar namespace nem banco, e não precisa: os dois já existem
        self.ready = database_user
        self.level = {"Surreal-Auth-NS": ns, "Surreal-Auth-DB": db} if database_user else {}

    @classmethod
    def from_env(cls, env=os.environ, timeout=5.0):
        """O do serviço; None sem URL. ValueError se a configuração não dá para usar (a mensagem nunca traz a senha)."""
        url, password = env.get("AGENT_STUDIO_SURREAL_URL", ""), env.get("AGENT_STUDIO_SURREAL_PASS", "")
        if not url:
            return None
        if not password:
            raise ValueError("AGENT_STUDIO_SURREAL_PASS vazio (item agent-studio do vault)")
        auth = env.get("AGENT_STUDIO_SURREAL_AUTH") or "root"
        if auth not in ("root", "database"):
            raise ValueError("AGENT_STUDIO_SURREAL_AUTH precisa ser root ou database")
        return cls(url, env.get("AGENT_STUDIO_SURREAL_USER") or "root", password,
                   ns=env.get("AGENT_STUDIO_SURREAL_NS") or "oute", db=env.get("AGENT_STUDIO_SURREAL_DB") or "studio",
                   timeout=timeout, database_user=auth == "database")

    def _rpc(self, sql, variables, scoped=True):
        headers = {"Accept": "application/json", "Content-Type": "application/json", "Authorization": self.auth,
                   **self.level}
        if scoped:
            headers.update({"Surreal-NS": self.ns, "Surreal-DB": self.db})
        body = json.dumps({"id": 1, "method": "query", "params": [sql, variables]}).encode()
        req = urllib.request.Request(self.url, data=body, headers=headers, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                out = json.load(r)
        except (OSError, ValueError) as e:  # URLError é OSError
            raise SurrealError(f"SurrealDB fora ou com erro: {e}") from e
        if out.get("error"):
            raise SurrealError(f"SurrealDB: {out['error']}")
        bad = [x.get("result") for x in out.get("result") or [] if x.get("status") != "OK"]
        if bad:
            raise SurrealError(f"SurrealDB: {bad[0]}")
        return out["result"]

    def _init(self):
        # namespace e banco precisam existir antes de usar (o SurrealDB 3 não cria sozinho)
        self._rpc(f"DEFINE NAMESPACE IF NOT EXISTS {self.ns}; USE NS {self.ns}; DEFINE DATABASE IF NOT EXISTS {self.db};",
                  {}, scoped=False)
        self.ready = True

    def apply(self, statements):
        """statements = [(sql, valor)]: cada sql usa só `$v` (o valor). Tudo numa transação."""
        if not statements:
            return
        if not self.ready:
            self._init()
        parts, variables = [], {}
        for i, (sql, value) in enumerate(statements):
            name = f"v{i}"
            parts.append(sql.replace("$v", "$" + name))
            variables[name] = value
        self._rpc("BEGIN TRANSACTION;\n" + "\n".join(parts) + "\nCOMMIT TRANSACTION;", variables)

    def query(self, sql, variables=None):
        """Leitura (testes e, depois, a API)."""
        if not self.ready:
            self._init()
        return self._rpc(sql, variables or {})
