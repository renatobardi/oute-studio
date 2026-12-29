"""Máquinas: as medidas que o coletor tira de cada uma (processador, memória, swap, disco) e o trabalho que roda nelas.

**Gravação.** O `host_metrics` do coletor chega em `/v1/metrics` com `service.name = oute-maquina`, a cada 30 s. Cada leitura
vira **uma linha** da `machine_samples`, com uma coluna por medida, e não uma linha por ponto na `metrics`: lá seriam ~10 linhas
com JSON por leitura. Cada parte da leitura vem num `resourceMetrics` próprio, com horas que diferem em poucos ms; o que cabe em
`SCRAPE_NS` é a mesma leitura. A chave sai da hora do primeiro ponto: o reenvio do mesmo lote não repete a linha.
Medida que não tem coluna aqui segue para a `metrics`, como qualquer outra: nada se perde.

**Leitura.** Tudo é calculado da `machine_samples` na hora da consulta, sem tabela de resumo. Os gráficos juntam as leituras em
até `POINTS` pontos, com a média e o pico de cada um: sem o pico, um período longo esconderia a memória que encheu por 2 min.

**Máquina sem medida** (a que ainda não tem o coletor da máquina) aparece com a hora do último dado dos agentes dela.
Aqui não há alerta: máquina fora do ar é do monitoramento.
"""
from . import alerts as alerts_mod, tz as tz_mod
from .otlp import BadPayload, _list, _payload, attrs, number, to_int

SEC = 1_000_000_000
SERVICE = "oute-maquina"
TABLE = "machine_samples"
SCRAPE_NS = 2 * SEC      # pontos a menos disto do primeiro são da mesma leitura (diferem em ms; a leitura é a cada 30 s)
FRESH_NS = 180 * SEC     # sem medida há mais que isto = desligada, ou o coletor dela parou
WORK_NS = 15 * 60 * SEC  # conversa com fato há menos que isto está "rodando agora"
PARTIAL_NS = 120 * SEC   # a leitura pode vir sem uma medida (a 1ª do coletor vem sem o processador): vale a última deste intervalo
POINTS = 160             # pontos por gráfico
LANE = 96                # faixas da linha do tempo (24 h = 15 min cada)
AGORA_LIMIT = 50
# a partir daqui a medida é destacada na tela
ATTENTION = {"mem": 0.90, "swap": 0.50, "disk": 0.85}

MEASURES = ("cpu", "cores", "load1", "mem_used", "mem_total", "swap_used", "swap_total", "disk_used", "disk_total", "uptime_s")
COLUMNS = [
    ("dedupe_key", "VARCHAR PRIMARY KEY"),  # m:<host>:<instância>:<hora da leitura>
    ("time", "TIMESTAMPTZ NOT NULL"),
    ("time_unix_nano", "UBIGINT NOT NULL"),
    ("host_name", "VARCHAR NOT NULL"),
    ("oute_instance", "VARCHAR"),
    ("cpu", "DOUBLE"),                      # fração em uso, média dos núcleos
    ("cores", "INTEGER"),
    ("load1", "DOUBLE"),                    # fila do processador, média de 1 min
    ("mem_used", "DOUBLE"), ("mem_total", "DOUBLE"),    # bytes; em uso = o que não está disponível
    ("swap_used", "DOUBLE"), ("swap_total", "DOUBLE"),
    ("disk_used", "DOUBLE"), ("disk_total", "DOUBLE"),  # total = usado + livre, sem a reserva do root (a conta do `df`)
    ("uptime_s", "DOUBLE"),
    ("received_at", "TIMESTAMPTZ NOT NULL"),
    ("received_unix_nano", "UBIGINT NOT NULL"),
]


# ------------------------------------------------ gravação
def _measure(name, a):
    """Nome do ponto e atributos -> a parte da leitura que ele traz; `None` = sem coluna aqui."""
    state = a.get("state")
    if name == "system.cpu.utilization" and state == "idle":
        return "idle"
    if name in ("system.memory.usage", "system.paging.usage") and state in ("used", "free"):
        return ("mem_" if name == "system.memory.usage" else "swap_") + state
    if name == "system.filesystem.usage" and a.get("mountpoint") == "/" and state in ("used", "free", "reserved"):
        return "disk_" + state
    return {"system.cpu.logical.count": "cores", "system.cpu.load_average.1m": "load1", "system.memory.limit": "mem_limit",
            "system.linux.memory.available": "mem_available", "system.uptime": "uptime_s"}.get(name)


def _row(host, instance, at, parts, received_ns):
    mean = lambda k: sum(parts[k]) / len(parts[k]) if k in parts else None   # noqa: E731
    total = lambda k: sum(parts[k]) if k in parts else None                  # noqa: E731
    idle, limit, available, used = mean("idle"), mean("mem_limit"), mean("mem_available"), total("mem_used")
    if limit is not None and available is not None:
        used = max(0.0, limit - available)   # Linux: o cache que o sistema devolve não é memória ocupada
    swap, swap_free, disk, disk_free = total("swap_used"), total("swap_free"), total("disk_used"), total("disk_free")
    return {
        "dedupe_key": f"m:{host}:{instance or ''}:{at}", "time_unix_nano": at, "host_name": host, "oute_instance": instance,
        "cpu": None if idle is None else min(1.0, max(0.0, 1 - idle)),
        "cores": None if "cores" not in parts else int(mean("cores")), "load1": mean("load1"),
        "mem_used": used, "mem_total": limit,
        "swap_used": swap, "swap_total": None if swap is None or swap_free is None else swap + swap_free,
        "disk_used": disk, "disk_total": None if disk is None or disk_free is None else disk + disk_free,
        "uptime_s": mean("uptime_s"), "received_unix_nano": received_ns,
    }


def take(payload, received_ns):
    """ExportMetricsServiceRequest -> (linhas da `machine_samples`, o payload sem o que virou linha)."""
    points, rest = {}, []
    for rm in _payload(payload, "resourceMetrics"):
        res = attrs((rm.get("resource") or {}).get("attributes"))
        host, instance = res.get("host.name"), res.get("oute.instance")
        if res.get("service.name") != SERVICE or not isinstance(host, str) or not host:
            rest.append(rm)
            continue
        scopes = []
        for sm in _list(rm, "scopeMetrics"):
            left = []
            for m in _list(sm, "metrics"):
                if not isinstance(m, dict):
                    raise BadPayload("metric não é objeto")
                kind = next((k for k in ("gauge", "sum") if isinstance(m.get(k), dict)), None)
                other = []
                for p in _list(m[kind], "dataPoints") if kind else []:
                    if not isinstance(p, dict):
                        raise BadPayload("dataPoint não é objeto")
                    part = _measure(m.get("name"), attrs(p.get("attributes")))
                    value = number(p["asInt"] if "asInt" in p else p.get("asDouble"), float)
                    at = to_int(p.get("timeUnixNano"))
                    if part and value is not None and at:
                        points.setdefault((host, None if instance is None else str(instance)), []).append((at, part, value))
                    else:
                        other.append(p)
                if kind is None:
                    left.append(m)
                elif other:
                    left.append({**m, kind: {**m[kind], "dataPoints": other}})
            if left:
                scopes.append({**sm, "metrics": left})
        if scopes:
            rest.append({**rm, "scopeMetrics": scopes})
    rows = []
    for (host, instance), found in points.items():
        start, parts = None, {}
        for at, part, value in sorted(found):
            if start is not None and at - start > SCRAPE_NS:
                rows.append(_row(host, instance, start, parts, received_ns))
                start, parts = None, {}
            start = at if start is None else start
            parts.setdefault(part, []).append(value)
        rows.append(_row(host, instance, start, parts, received_ns))
    return rows, {**payload, "resourceMetrics": rest}


# ------------------------------------------------ leitura
def _dicts(cur):
    names = [d[0] for d in cur.description]
    return [dict(zip(names, r)) for r in cur.fetchall()]


def _frac(used, total):
    return None if used is None or not total else min(1.0, used / total)


def _latest(con, at_ns, host=None):
    """{máquina: a última leitura até `at_ns`}."""
    where, params = (" AND host_name = ?", [host]) if host else ("", [])
    cols = ", ".join(f"arg_max(s.{c}, s.time_unix_nano) AS {c}" for c in MEASURES)
    rows = _dicts(con.execute(
        f"WITH l AS (SELECT host_name, max(time_unix_nano) AS last_ns FROM {TABLE} WHERE time_unix_nano <= ?{where} GROUP BY 1) "
        f"SELECT s.host_name AS host, any_value(l.last_ns) AS last_ns, {cols} FROM {TABLE} s JOIN l ON l.host_name = s.host_name "
        f"AND s.time_unix_nano <= l.last_ns AND s.time_unix_nano >= l.last_ns - {PARTIAL_NS} GROUP BY 1", [at_ns, *params]))
    for r in rows:
        r["mem"], r["swap"], r["disk"] = (_frac(r[f"{k}_used"], r[f"{k}_total"]) for k in ("mem", "swap", "disk"))
        r["attention"] = [k for k, top in ATTENTION.items() if r[k] is not None and r[k] >= top]
    return {r["host"]: r for r in rows}


def _working(con, at_ns, host=None):
    """As conversas com fato nos últimos `WORK_NS`, a mais recente primeiro. Nenhum conteúdo é lido."""
    where, params = (" AND host_name = ?", [host]) if host else ("", [])
    part = "SELECT session_id, host_name, oute_agent, oute_task_id, oute_swarm_round, oute_repo, time_unix_nano AS t FROM {} " \
           "WHERE time_unix_nano > ? AND time_unix_nano <= ? AND session_id IS NOT NULL" + where
    window = [max(0, at_ns - WORK_NS), at_ns, *params]
    last = ", ".join(f"arg_max({c}, t) AS {n}" for c, n in (("host_name", "host"), ("oute_agent", "agent"), ("oute_task_id", "task"),
                                                            ("oute_swarm_round", "round"), ("oute_repo", "repo")))
    rows = _dicts(con.execute(f"SELECT session_id AS id, max(t) AS last_ns, {last} FROM ({part.format('spans')} UNION ALL "
                              f"{part.format('logs')}) GROUP BY 1 ORDER BY last_ns DESC, id", window * 2))
    for r in rows:
        r["idle_ns"] = at_ns - r["last_ns"]
    return rows


def _machine(host, names, sample, last_ns, at_ns, always_on, working):
    """Uma máquina da tela. `state`: `on` (com medida), `unmeasured` (há dado dos agentes, mas não medida) ou `off`."""
    if sample and at_ns - sample["last_ns"] <= FRESH_NS:
        state = "on"
    else:
        state = "unmeasured" if last_ns is not None and at_ns - last_ns <= WORK_NS else "off"
    seen = max((t for t in (last_ns, sample and sample["last_ns"]) if t is not None), default=None)
    return {"host": host, "name": names.get(host, host), "state": state, "always_on": always_on, "sample": sample if state == "on" else None,
            "last_ns": seen, "idle_ns": None if seen is None else at_ns - seen, "working": working}


def now(con, at_ns, cfg, names):
    """Todas as máquinas (com medida, com dado de agente, sempre ligadas ou com nome na config) e o que roda em cada uma."""
    samples = _latest(con, at_ns)
    last = alerts_mod.last_data(con, alerts_mod.lookback(at_ns, cfg), at_ns)
    working = _working(con, at_ns)
    hosts = {*samples, *last, *names, *cfg.always_on_hosts}
    machines = [_machine(h, names, samples.get(h), last.get(h, (None,))[0], at_ns, h in cfg.always_on_hosts,
                         sum(w["host"] == h for w in working)) for h in hosts]
    order = {"on": 0, "unmeasured": 1, "off": 2}
    machines.sort(key=lambda m: (order[m["state"]], -m["working"], m["name"].lower()))
    for w in working:
        w["machine"] = names.get(w["host"], w["host"])
    return {"machines": machines, "working": working[:AGORA_LIMIT], "working_total": len(working), "at_ns": at_ns}


def one(con, host, at_ns, cfg, names):
    """A máquina `host` agora; `None` = nunca mandou nada nem está na config."""
    sample = _latest(con, at_ns, host).get(host)
    last = alerts_mod.last_data(con, alerts_mod.lookback(at_ns, cfg), at_ns).get(host, (None,))[0]
    working = _working(con, at_ns, host)
    if sample is None and last is None and host not in names and host not in cfg.always_on_hosts:
        return None
    return {"m": _machine(host, names, sample, last, at_ns, host in cfg.always_on_hosts, len(working)),
            "working": working[:AGORA_LIMIT], "working_total": len(working), "at_ns": at_ns}


def _step(from_ns, to_ns, parts, floor_ns):
    return max(floor_ns, -(-(to_ns - from_ns) // parts))


def _ticks(from_ns, to_ns, tz, n=5):
    """`n` rótulos do eixo, igualmente espaçados: a hora, com o dia quando a janela passa de um."""
    fmt = "%H:%M" if to_ns - from_ns <= 26 * 3600 * SEC else "%d/%m %Hh" if to_ns - from_ns <= 8 * 86400 * SEC else "%d/%m"
    return [tz_mod.local(from_ns + (to_ns - from_ns) * i // n, tz).strftime(fmt) for i in range(n)]


def _path(points, key, top, step):
    """O traço em caixa de 1000 × 100, com um corte onde faltou medida (máquina desligada não vira linha reta)."""
    out, prev = [], None
    for p in points:
        if p[key] is None:
            prev = None
            continue
        out.append(f"{'L' if prev is not None and p['b'] - prev <= step else 'M'}{p['x'] * 1000:.1f} {100 - min(1.0, p[key] / top) * 100:.1f}")
        prev = p["b"]
    # ponto sozinho entre dois cortes: um traço de tamanho zero, para não sumir
    return " ".join(s + (" h0.1" if s[0] == "M" and (i + 1 == len(out) or out[i + 1][0] == "M") else "") for i, s in enumerate(out))


CHARTS = (("cpu", "Processador", "cpu", None), ("mem", "Memória em uso", "mem_used", "mem_total"),
          ("swap", "Swap em uso", "swap_used", "swap_total"), ("disk", "Disco em uso", "disk_used", "disk_total"))


def history(con, host, from_ns, to_ns, tz):
    """Os quatro gráficos da máquina na janela: média e pico por ponto. A escala vai até o tamanho da máquina."""
    step = _step(from_ns, to_ns, POINTS, 60 * SEC)
    cols = ", ".join(f"avg({c}) AS {k}, max({c}) AS {k}_peak" + (f", max({t}) AS {k}_total" if t else "") for k, _, c, t in CHARTS)
    rows = _dicts(con.execute(
        f"SELECT ((time_unix_nano - ?::UBIGINT) // ?::UBIGINT)::BIGINT AS b, count(*) AS n, {cols} FROM {TABLE} "
        "WHERE host_name = ? AND time_unix_nano >= ? AND time_unix_nano < ? GROUP BY 1 ORDER BY 1", [from_ns, step, host, from_ns, to_ns]))
    for r in rows:
        r["x"], r["at_ns"] = min(1.0, (r["b"] + 0.5) * step / (to_ns - from_ns)), from_ns + r["b"] * step
    width, charts = 1000 * step / (to_ns - from_ns), []
    for key, title, _, total in CHARTS:
        top = 1.0 if total is None else max((r[f"{key}_total"] or 0 for r in rows), default=0)
        points = [{"b": r["b"], "x": r["x"], "at_ns": r["at_ns"], "avg": r[key], "peak": r[f"{key}_peak"]} for r in rows if r[key] is not None]
        if not points or not top:
            charts.append({"key": key, "title": title, "points": [], "top": None, "peak": None, "avg_path": "", "peak_path": ""})
            continue
        charts.append({"key": key, "title": title, "points": points, "top": top, "peak": max(p["peak"] for p in points),
                       "avg_path": _path(points, "avg", top, 1), "peak_path": _path(points, "peak", top, 1)})
    return {"charts": charts, "samples": sum(r["n"] for r in rows), "width": width, "step_s": step // SEC, "ticks": _ticks(from_ns, to_ns, tz)}


def lanes(con, from_ns, to_ns, tz, names, host=None):
    """A linha do tempo: em cada máquina, quando houve medida (ligada) e quando houve trabalho de agente. -> trechos em 0 a 1."""
    step = _step(from_ns, to_ns, LANE, 60 * SEC)
    where, params = (" AND host_name = ?", [host]) if host else ("", [])
    window = [from_ns, step, from_ns, to_ns, *params]
    part = "SELECT DISTINCT host_name AS host, ((time_unix_nano - ?::UBIGINT) // ?::UBIGINT)::BIGINT AS b, '{}' AS kind FROM {} " \
           "WHERE time_unix_nano >= ? AND time_unix_nano < ?" + where + "{}"
    work = " AND session_id IS NOT NULL AND host_name IS NOT NULL"
    found = {}
    for h, b, kind in con.execute("SELECT DISTINCT host, b, kind FROM (" + " UNION ALL ".join(
            (part.format("on", TABLE, ""), part.format("work", "logs", work), part.format("work", "spans", work))) + ") ORDER BY 1, 3, 2",
            window * 3).fetchall():
        found.setdefault(h, {"on": [], "work": []})[kind].append(b)

    def spans(buckets):
        out = []
        for b in buckets:
            if out and out[-1][1] == b:
                out[-1][1] = b + 1
            else:
                out.append([b, b + 1])
        size = to_ns - from_ns
        return [{"x": a * step / size, "w": min(1.0, z * step / size) - a * step / size, "from_ns": from_ns + a * step,
                 "to_ns": min(to_ns, from_ns + z * step)} for a, z in out]

    rows = [{"host": h, "name": names.get(h, h), "on": spans(f["on"]), "work": spans(f["work"])} for h, f in found.items()]
    rows.sort(key=lambda r: r["name"].lower())
    return {"rows": rows, "ticks": _ticks(from_ns, to_ns, tz), "step_s": step // SEC}
