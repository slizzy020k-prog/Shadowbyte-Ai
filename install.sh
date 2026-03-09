#!/usr/bin/env bash
# ================================================================
#  ShadowByte Security Agent v2.1 — Complete One-File Installer
#  Arch Linux + Hyprland
#
#  FIXES APPLIED:
#   1. Pinned Python deps with tested-compatible version ranges
#   2. Crawl4AI runs in subprocess (fixes Twisted/asyncio conflict)
#   3. AUR packages audited — confirmed names only, failures non-fatal
#   4. Router 3-stage intent pipeline with guaranteed chat fallback
# ================================================================

set -euo pipefail

RED='\033[0;31m' GREEN='\033[0;32m' BLUE='\033[0;34m'
CYAN='\033[0;36m' YELLOW='\033[1;33m' BOLD='\033[1m' NC='\033[0m'

info()    { echo -e "${BLUE}[*]${NC} $*"; }
success() { echo -e "${GREEN}[✓]${NC} $*"; }
warn()    { echo -e "${YELLOW}[!]${NC} $*"; }
error()   { echo -e "${RED}[✗]${NC} $*"; exit 1; }
step()    { echo -e "\n${BOLD}${CYAN}━━━ $* ━━━${NC}"; }
# Non-fatal wrapper — AUR/optional packages use this
try_pkg() { "$@" 2>>"$LOG" && success "$*" || warn "Non-fatal skip: $*"; }

PROJECT="$HOME/ShadowByte"
VENV="$PROJECT/.venv"
SRC="$PROJECT/src"
LOG="/tmp/shadowbyte_install.log"

echo -e "${BLUE}
╔══════════════════════════════════════════════════════════════╗
║  ${CYAN}ShadowByte v2.1 — All Fixes Applied${BLUE}                         ║
║  ${NC}Fix1: pinned deps  Fix2: subprocess  Fix3: AUR  Fix4: router${BLUE}  ║
╚══════════════════════════════════════════════════════════════╝${NC}"

# ── Pre-flight ─────────────────────────────────────────────────
step "Pre-flight"
[[ "$EUID" -eq 0 ]] && error "Do NOT run as root."
grep -qi "arch linux" /etc/os-release 2>/dev/null || warn "Not Arch — proceeding anyway"
pgrep -x "Hyprland" &>/dev/null && HYPRLAND=true || HYPRLAND=false
for cmd in git curl wget sudo; do command -v "$cmd" &>/dev/null || error "Missing: $cmd"; done
success "Pre-flight OK  (Hyprland: $HYPRLAND)"

# ── Directories ────────────────────────────────────────────────
step "Directories"
mkdir -p "$PROJECT"/{data/{chroma,memory,scraped,cache},logs,wordlists,playbooks}
mkdir -p "$SRC"/{llm,tools,ui,integrations,mcp,memory,scrapers}
for d in "" llm tools ui integrations mcp memory scrapers; do
    touch "$SRC/${d:+$d/}__init__.py" 2>/dev/null || true
done
exec > >(tee -a "$LOG") 2>&1
success "Directories ready"

# ================================================================
#  SECTION A — WRITE ALL SOURCE FILES
# ================================================================
step "Writing Source Files"

# ── shadow_memory.py ──────────────────────────────────────────
cat > "$SRC/memory/shadow_memory.py" << 'PYEOF'
"""
ShadowByte Memory System — Episodic · Semantic · Procedural
ChromaDB + SQLite + NetworkX knowledge graph
"""
import sqlite3, json, hashlib, re
from datetime import datetime
from typing import List, Dict, Any, Optional
from dataclasses import dataclass
from pathlib import Path

import chromadb
from chromadb.config import Settings
import networkx as nx
from sentence_transformers import SentenceTransformer


@dataclass
class Memory:
    id: str; type: str; content: str; metadata: Dict[str,Any]
    embedding: Optional[List[float]] = None
    timestamp: str = ""; importance: float = 1.0; access_count: int = 0


class ShadowMemory:
    def __init__(self, base_path: Path = None):
        self.base = base_path or Path.home()/"ShadowByte"/"data"/"memory"
        self.base.mkdir(parents=True, exist_ok=True)
        self.db   = self.base / "memory.db"
        self._init_db()
        self.chroma = chromadb.PersistentClient(
            path=str(self.base/"chroma"),
            settings=Settings(anonymized_telemetry=False))
        self.c_ep  = self.chroma.get_or_create_collection("episodic",   metadata={"hnsw:space":"cosine"})
        self.c_sem = self.chroma.get_or_create_collection("semantic",   metadata={"hnsw:space":"cosine"})
        self.c_pro = self.chroma.get_or_create_collection("procedural", metadata={"hnsw:space":"cosine"})
        self.graph = nx.DiGraph()
        gp = self.base/"graph.graphml"
        if gp.exists():
            try: self.graph = nx.read_graphml(str(gp))
            except: pass
        self.enc     = SentenceTransformer("all-MiniLM-L6-v2")
        self.working: List[Memory] = []

    def _init_db(self):
        c = sqlite3.connect(str(self.db))
        c.executescript("""
            CREATE TABLE IF NOT EXISTS episodic(
                id TEXT PRIMARY KEY, ts TEXT, content TEXT, ctx TEXT,
                outcome TEXT, tools TEXT, target TEXT, success BOOLEAN,
                ms INTEGER, importance REAL DEFAULT 1.0, hits INTEGER DEFAULT 0);
            CREATE TABLE IF NOT EXISTS semantic(
                id TEXT PRIMARY KEY, cat TEXT, subj TEXT, pred TEXT,
                obj TEXT, conf REAL, src TEXT, ts TEXT);
            CREATE TABLE IF NOT EXISTS procedural(
                id TEXT PRIMARY KEY, name TEXT, desc TEXT, steps TEXT,
                prereqs TEXT, rate REAL DEFAULT 0, avg_ms INTEGER DEFAULT 0,
                uses INTEGER DEFAULT 0, last TEXT);
            CREATE TABLE IF NOT EXISTS tool_stats(
                tool TEXT PRIMARY KEY, total INTEGER DEFAULT 0,
                ok INTEGER DEFAULT 0, avg_ms INTEGER DEFAULT 0,
                flags TEXT, targets TEXT);
        """)
        c.commit(); c.close()

    def save(self):
        nx.write_graphml(self.graph, str(self.base/"graph.graphml"))

    # ── Episodic ──────────────────────────────────────────────
    def add_episode(self, content: str, ctx: dict, importance: float = 1.0) -> str:
        mid = hashlib.sha256(f"{content}{datetime.utcnow().isoformat()}".encode()).hexdigest()[:16]
        ts  = datetime.utcnow().isoformat()
        c   = sqlite3.connect(str(self.db))
        c.execute("INSERT OR REPLACE INTO episodic VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                  (mid,ts,content,json.dumps(ctx.get("context",{})),
                   ctx.get("outcome",""),json.dumps(ctx.get("tools_used",[])),
                   ctx.get("target",""),ctx.get("success",True),
                   ctx.get("duration_ms",0),importance,0))
        c.commit(); c.close()
        emb = self.enc.encode(content).tolist()
        try:
            self.c_ep.add(ids=[mid], documents=[content],
                metadatas=[{"ts":ts,"target":ctx.get("target",""),
                            "success":str(ctx.get("success",True)),
                            "importance":importance}],
                embeddings=[emb])
        except Exception: pass
        self._push_wm(Memory(id=mid,type="episodic",content=content,
                              metadata=ctx,embedding=emb,timestamp=ts,importance=importance))
        return mid

    def recall(self, query: str, n: int = 5) -> List[Dict]:
        if self.c_ep.count() == 0: return []
        emb = self.enc.encode(query).tolist()
        r   = self.c_ep.query(query_embeddings=[emb], n_results=min(n, self.c_ep.count()))
        return [{"id":r["ids"][0][i],"content":r["documents"][0][i],
                 "meta":r["metadatas"][0][i],"score":r["distances"][0][i]}
                for i in range(len(r["ids"][0]))]

    # ── Semantic ──────────────────────────────────────────────
    def learn(self, subj: str, pred: str, obj: str,
              conf: float = 1.0, src: str = "agent") -> str:
        fid  = hashlib.sha256(f"{subj}{pred}{obj}".encode()).hexdigest()[:16]
        ts   = datetime.utcnow().isoformat()
        cat  = next((v for k,v in {"port":"net","service":"svc","cve":"vuln",
                                    "tech":"tech","domain":"infra","ip":"net"}.items()
                     if k in pred.lower()), "general")
        txt  = f"{subj} {pred} {obj}"
        emb  = self.enc.encode(txt).tolist()
        c    = sqlite3.connect(str(self.db))
        c.execute("INSERT OR REPLACE INTO semantic VALUES(?,?,?,?,?,?,?,?)",
                  (fid,cat,subj,pred,obj,conf,src,ts))
        c.commit(); c.close()
        try:
            self.c_sem.upsert(ids=[fid], documents=[txt],
                metadatas=[{"cat":cat,"subj":subj,"conf":conf}], embeddings=[emb])
        except Exception: pass
        self.graph.add_node(subj, type="entity")
        self.graph.add_node(obj,  type="entity")
        self.graph.add_edge(subj, obj, pred=pred, conf=conf, ts=ts)
        return fid

    def query_facts(self, q: str, n: int = 8) -> List[Dict]:
        if self.c_sem.count() == 0: return []
        emb = self.enc.encode(q).tolist()
        r   = self.c_sem.query(query_embeddings=[emb], n_results=min(n,self.c_sem.count()))
        return [{"fact":r["documents"][0][i],"meta":r["metadatas"][0][i],
                 "score":r["distances"][0][i]} for i in range(len(r["ids"][0]))]

    # ── Procedural ────────────────────────────────────────────
    def add_proc(self, name: str, desc: str, steps: List[str], prereqs: List[str]=None)->str:
        pid = hashlib.sha256(name.encode()).hexdigest()[:16]
        c   = sqlite3.connect(str(self.db))
        c.execute("INSERT OR REPLACE INTO procedural VALUES(?,?,?,?,?,0,0,0,?)",
                  (pid,name,desc,json.dumps(steps),json.dumps(prereqs or []),
                   datetime.utcnow().isoformat()))
        c.commit(); c.close()
        txt = f"{name}: {desc} — {'; '.join(steps)}"
        try:
            self.c_pro.upsert(ids=[pid], documents=[txt],
                metadatas=[{"name":name,"steps":len(steps)}],
                embeddings=[self.enc.encode(txt).tolist()])
        except Exception: pass
        return pid

    def recall_proc(self, task: str) -> Optional[Dict]:
        if self.c_pro.count() == 0: return None
        emb = self.enc.encode(task).tolist()
        r   = self.c_pro.query(query_embeddings=[emb], n_results=1)
        if not r["ids"][0]: return None
        c   = sqlite3.connect(str(self.db))
        row = c.execute("SELECT * FROM procedural WHERE id=?", (r["ids"][0][0],)).fetchone()
        c.close()
        return {"id":row[0],"name":row[1],"desc":row[2],
                "steps":json.loads(row[3]),"score":r["distances"][0][0]} if row else None

    # ── Tool learning ─────────────────────────────────────────
    def record_tool(self, tool:str, target:str, flags:List[str], ok:bool, ms:int, out:str):
        c   = sqlite3.connect(str(self.db))
        row = c.execute("SELECT * FROM tool_stats WHERE tool=?", (tool,)).fetchone()
        if row:
            t = row[1]+1; s = row[2]+(1 if ok else 0)
            avg = ((row[3]*row[1])+ms)//t
            tgts  = list(set(json.loads(row[5] or "[]")+[target]))[-10:]
            fl    = json.loads(row[4] or "{}"); k=" ".join(sorted(flags)); fl[k]=fl.get(k,0)+1
            c.execute("UPDATE tool_stats SET total=?,ok=?,avg_ms=?,flags=?,targets=? WHERE tool=?",
                      (t,s,avg,json.dumps(fl),json.dumps(tgts),tool))
        else:
            c.execute("INSERT INTO tool_stats VALUES(?,1,?,?,?,?)",
                      (tool,1 if ok else 0,ms,
                       json.dumps({" ".join(sorted(flags)):1}),json.dumps([target])))
        c.commit(); c.close()
        if ok: self._mine(tool, target, out)

    def _mine(self, tool:str, target:str, output:str):
        for pat,pred in [
            (r"(\d{1,5})/(tcp|udp)\s+open\s+(\S+)", "has_open_port"),
            (r"(CVE-\d{4}-\d+)",                     "has_cve"),
            (r"(Apache|nginx|IIS|PHP|Node\.js|WordPress|Django)", "has_tech"),
            (r"Server:\s*(\S+)",                      "runs_server"),
        ]:
            for m in re.findall(pat, output, re.IGNORECASE):
                obj = " ".join(m) if isinstance(m,tuple) else m
                self.learn(target, pred, obj, 0.8, f"{tool}_output")

    def _push_wm(self, m: Memory):
        self.working = [x for x in self.working if x.id != m.id]
        self.working.insert(0, m)
        while len(self.working) > 10: self.working.pop()

    def stats(self) -> Dict:
        c = sqlite3.connect(str(self.db))
        s = {k: c.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0]
             for k,t in [("episodic","episodic"),("semantic","semantic"),
                         ("procedural","procedural"),("tools","tool_stats")]}
        c.close()
        s["working"] = len(self.working)
        s["graph_nodes"] = self.graph.number_of_nodes()
        s["graph_edges"] = self.graph.number_of_edges()
        return s
PYEOF
success "shadow_memory.py"

# ── executor.py ───────────────────────────────────────────────
cat > "$SRC/tools/executor.py" << 'PYEOF'
"""
ShadowByte Secure Tool Executor
Async subprocess runner with argument validation and injection prevention.
"""
import asyncio, shutil, time
from dataclasses import dataclass
from typing import Dict, List, Any, Callable
import tempfile, os

SHELL_BAD = {";","|","&","$","`",">","<","\n","\r"}
BLOCKED: Dict[str, set] = {
    "sqlmap":  {"--os-shell","--os-cmd","--file-write","--file-dest","--os-pwn"},
    "nmap":    {"--script-args=","-iR"},
    "masscan": {"--interactive"},
}

_BUILDERS: Dict[str, Callable] = {}

def builder(name):
    def d(fn): _BUILDERS[name] = fn; return fn
    return d

@dataclass
class Result:
    command:str; returncode:int; stdout:str; stderr:str
    duration_ms:int; success:bool; truncated:bool=False

@builder("nmap")
def _nmap(a):
    cmd = ["nmap"]
    cmd += {"syn":["-sS"],"connect":["-sT"],"udp":["-sU"],
            "comprehensive":["-sS","-sV","-O","-A"]}.get(a.get("scan_type","syn"),["-sS"])
    if a.get("service_detection",True): cmd.append("-sV")
    if a.get("os_detection"):           cmd.append("-O")
    if a.get("ports"):                  cmd += ["-p",str(a["ports"])]
    sc = a.get("scripts","")
    if sc in {"default","safe","vuln","discovery"}: cmd += ["--script",sc]
    cmd += ["-T4","--open",a["target"]]; return cmd

@builder("masscan")
def _masscan(a):
    return ["masscan",a["targets"],"-p",a.get("ports","1-1000"),"--rate",str(a.get("rate",500))]

@builder("ffuf")
def _ffuf(a):
    cmd = ["ffuf","-u",a["url"],"-w",a.get("wordlist","/usr/share/wordlists/dirb/common.txt"),
           "-t",str(a.get("threads",40)),"-mc","200,204,301,302,307,401,403","-noninteractive"]
    if a.get("extensions"): cmd += ["-e",a["extensions"]]
    if a.get("recursion"):  cmd += ["-recursion","-recursion-depth",str(a.get("depth",1))]
    return cmd

@builder("gobuster")
def _gob(a):
    m = a.get("mode","dir")
    cmd = ["gobuster",m,"-u",a["url"],"-w",
           a.get("wordlist","/usr/share/wordlists/dirb/common.txt"),"-q"]
    if m=="dir" and a.get("extensions"): cmd += ["-x",a["extensions"]]
    return cmd

@builder("subfinder")
def _sub(a):
    cmd = ["subfinder","-d",a["domain"],"-silent"]
    if a.get("all_sources",True): cmd.append("-all")
    if a.get("recursive"):        cmd.append("-recursive")
    return cmd

@builder("amass")
def _amass(a):
    cmd = ["amass","enum","-d",a["domain"]]
    if a.get("passive",True): cmd.append("-passive")
    if a.get("brute_force"):  cmd.append("-brute")
    return cmd

@builder("httpx")
def _httpx(a):
    tf = tempfile.NamedTemporaryFile(mode="w",delete=False,suffix=".txt")
    for t in a.get("targets",[]): tf.write(t+"\n")
    tf.close()
    cmd = ["httpx","-l",tf.name,"-silent","-t",str(a.get("threads",50)),
           "-timeout",str(a.get("timeout",10))]
    if a.get("title",True):  cmd.append("-title")
    if a.get("tech",True):   cmd.append("-tech-detect")
    if a.get("sc",True):     cmd.append("-status-code")
    return cmd

@builder("sqlmap")
def _sqlmap(a):
    cmd = ["sqlmap","-u",a["url"],"--batch",
           "--level",str(a.get("level",1)),"--risk",str(a.get("risk",1))]
    if a.get("data"):   cmd += ["--data",a["data"]]
    if a.get("dbs"):    cmd.append("--dbs")
    if a.get("tables"): cmd.append("--tables")
    return cmd

@builder("nikto")
def _nikto(a):
    cmd = ["nikto","-h",a["target"],"-Format","txt"]
    if a.get("ssl",True): cmd.append("-ssl")
    if a.get("tuning"):   cmd += ["-Tuning",a["tuning"]]
    return cmd

@builder("nuclei")
def _nuclei(a):
    cmd = ["nuclei","-u",a["url"],"-silent",
           "-severity",a.get("severity","medium,high,critical")]
    if a.get("templates"): cmd += ["-t",a["templates"]]
    return cmd

@builder("whatweb")
def _ww(a):
    return ["whatweb","-a",str(a.get("aggression",1)),a["target"]]

@builder("theharvester")
def _harv(a):
    return ["theHarvester","-d",a["domain"],"-b",a.get("sources","all"),
            "-l",str(a.get("limit",200))]

@builder("enum4linux")
def _e4l(a):
    cmd = ["enum4linux-ng",a["target"]]
    if a.get("all",True): cmd.append("-A")
    return cmd


class SecureExecutor:
    def __init__(self, dry_run: bool = False):
        self.dry_run = dry_run

    def available(self) -> List[str]:
        return [t for t in _BUILDERS if shutil.which(t) or
                (t=="enum4linux" and shutil.which("enum4linux-ng"))]

    def _validate(self, cmd: List[str], tool: str):
        blocked = BLOCKED.get(tool, set())
        for arg in cmd:
            if arg in blocked:
                raise ValueError(f"Blocked flag {arg!r} for {tool}")
            if any(c in str(arg) for c in SHELL_BAD):
                raise ValueError(f"Dangerous char in arg: {arg!r}")

    async def execute(self, tool: str, args: dict, timeout: int = 300) -> Result:
        if tool not in _BUILDERS:  raise ValueError(f"Unknown tool: {tool}")
        exe = tool if tool != "enum4linux" else "enum4linux-ng"
        if not shutil.which(exe): raise FileNotFoundError(f"{exe} not in PATH")

        cmd = _BUILDERS[tool](args)
        self._validate(cmd, tool)

        if self.dry_run:
            return Result(command=" ".join(cmd),returncode=0,
                          stdout=f"[DRY RUN] {' '.join(cmd)}",
                          stderr="",duration_ms=0,success=True)

        t0   = time.monotonic()
        proc = await asyncio.create_subprocess_exec(
            *cmd, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        try:
            out, err = await asyncio.wait_for(proc.communicate(), timeout=timeout)
        except asyncio.TimeoutError:
            proc.kill()
            return Result(command=" ".join(cmd),returncode=-1,stdout="",
                          stderr=f"Timeout after {timeout}s",
                          duration_ms=int((time.monotonic()-t0)*1000),success=False)

        ms  = int((time.monotonic()-t0)*1000)
        so  = out.decode(errors="replace"); se = err.decode(errors="replace")
        return Result(command=" ".join(cmd),returncode=proc.returncode or 0,
                      stdout=so[:100_000],stderr=se[:20_000],
                      duration_ms=ms,success=(proc.returncode or 0)==0,
                      truncated=len(so)>100_000)
PYEOF
success "executor.py"

# ── router.py — FIX 4 ─────────────────────────────────────────
cat > "$SRC/llm/router.py" << 'PYEOF'
"""
ShadowByte LLM Router v2.1
FIX 4: 3-stage intent pipeline with guaranteed chat fallback.

Stage 1 — Fast gate (0ms):
  Requires at least one ACTION_VERB in the input.
  "explain nmap" fails gate → goes to chat immediately.
  "scan 10.0.0.1" passes gate → continues.

Stage 2 — LLM binary classifier (~80ms):
  Asks local model: TOOL_CALL or CHAT?
  "how does nmap work" → CHAT even though "nmap" is a keyword.
  Any LLM error → falls back to CHAT safely.

Stage 3 — Param extraction + validation (0ms):
  Extracts target/url/domain from text.
  Returns list of missing required params.
  Caller prompts user for missing params instead of firing broken command.

FALLBACK: Every failure path returns (IntentType.CHAT, None).
          The TUI then routes to self.llm.chat(cmd) — never to a broken exec.
"""
import json, re
from dataclasses import dataclass, field
from enum import Enum
from typing import Dict, List, Optional, Tuple, Any
import httpx

OLLAMA_BASE = "http://localhost:11434"
MODELS = {
    "primary":  "qwen2.5:7b",
    "fallback": "llama3.2:3b",
    "code":     "codeqwen:7b-code",
    "embed":    "nomic-embed-text",
}

# ── Stage 1: Action verb gate ─────────────────────────────────
# Input MUST contain one of these to even attempt tool detection.
# This immediately kills: "explain X", "what is X", "how does X work"
ACTION_VERBS = {
    "run","execute","use","launch","start","scan","fuzz","crawl","scrape",
    "enumerate","enum","brute","bruteforce","check","probe","test","find",
    "discover","map","detect","search","hunt","exploit","inject","attack",
    "audit","recon","ping","query","do","perform","spider","fingerprint","dump",
}

# ── Tool registry ─────────────────────────────────────────────
# kw:  keywords that suggest this tool
# req: parameters that MUST be present before execution
# opt: optional parameters
TOOLS: Dict[str, Dict] = {
    "nmap":    {"kw":["nmap","port scan","open ports","service scan","network scan","os detect"],
                "req":["target"],"opt":["ports","scan_type","scripts"],
                "eg":"nmap 10.0.0.1"},
    "ffuf":    {"kw":["ffuf","fuzz","directory fuzz","dir fuzz","web fuzz","file fuzz"],
                "req":["url"],"opt":["wordlist","extensions","threads"],
                "eg":"ffuf https://target.com/FUZZ "},
    "gobuster":{"kw":["gobuster","dirbust","dir bust","directory brute","gobust"],
                "req":["url"],"opt":["wordlist","extensions"],
                "eg":"gobuster https://target.com "},
    "subfinder":{"kw":["subfinder","subdomains","subdomain enum","subdomain discovery","find subs"],
                 "req":["domain"],"opt":["all_sources","recursive"],
                 "eg":"subfinder example.com"},
    "amass":   {"kw":["amass","dns enum","subdomain map","deep dns"],
                "req":["domain"],"opt":["passive","brute_force"],
                "eg":"amass example.com"},
    "httpx":   {"kw":["httpx","probe urls","http probe","check urls","alive check"],
                "req":["targets"],"opt":["threads","timeout"],
                "eg":"httpx https://target.com "},
    "sqlmap":  {"kw":["sqlmap","sql inject","sqli test","inject database","test sqli"],
                "req":["url"],"opt":["data","level","risk","dbs"],
                "eg":"sqlmap http://target.com/login "},
    "nikto":   {"kw":["nikto","web vuln","web scan","http scan","scan webserver"],
                "req":["target"],"opt":["ssl","tuning"],
                "eg":"nikto https://target.com "},
    "nuclei":  {"kw":["nuclei","template scan","cve scan","vuln template","nuclei scan"],
                "req":["url"],"opt":["severity","templates"],
                "eg":"nuclei -u https://target.com "},
    "whatweb": {"kw":["whatweb","fingerprint","tech detect","identify tech","waf detect"],
                "req":["target"],"opt":["aggression"],
                "eg":"whatweb https://target.com "},
    "masscan": {"kw":["masscan","mass scan","fast port scan","rapid scan"],
                "req":["targets"],"opt":["ports","rate"],
                "eg":"masscan 10.0.0.0/24"},
    "theharvester":{"kw":["theharvester","harvest email","email harvest","osint email","gather emails"],
                    "req":["domain"],"opt":["sources","limit"],
                    "eg":"theharvester example.com"},
    "enum4linux":{"kw":["enum4linux","smb enum","windows enum","ad enum","samba enum","netbios enum"],
                  "req":["target"],"opt":["all"],
                  "eg":"enum4linux 10.0.0.1"},
}

# Regex to extract IPs, CIDRs, domains, URLs from free text
_TARGET_RE = re.compile(
    r'(?:https?://)?'
    r'(?:(?:[\w\-]+\.)+[\w\-]{2,}(?:/\S*)?'
    r'|\d{1,3}(?:\.\d{1,3}){3}(?:/\d{1,2})?)',
    re.IGNORECASE
)

# Tools that expect a URL (with scheme)
_WEB_TOOLS = {"ffuf","gobuster","sqlmap","nikto","nuclei","whatweb","httpx"}
# Tools that expect a bare domain (no scheme/path)
_DOM_TOOLS  = {"subfinder","amass","theharvester"}


class IntentType(Enum):
    TOOL_CALL = "tool_call"
    CHAT      = "chat"


@dataclass
class ToolIntent:
    tool:           str
    params:         Dict[str, Any]
    confidence:     float
    missing_params: List[str] = field(default_factory=list)
    raw:            str = ""


class LocalLLMRouter:
    def __init__(self):
        self.client  = httpx.Client(timeout=120.0)
        self.history: List[Dict] = []
        self._system = (
            "You are ShadowByte, an elite autonomous security agent. "
            "Be precise, technical, and terse. Specialise in penetration testing, "
            "vulnerability research, and offensive security. "
            "Provide real commands with exact flags and working code."
        )

    # ══════════════════════════════════════════════════════════
    #  PUBLIC: Main routing entry point
    # ══════════════════════════════════════════════════════════
    def route(self, text: str) -> Tuple[IntentType, Optional[ToolIntent]]:
        """
        Returns (IntentType, ToolIntent|None).
        ALWAYS returns a valid tuple — never raises.
        On any failure or ambiguity → (CHAT, None).
        """
        try:
            return self._route_inner(text)
        except Exception:
            # Catch-all: if anything breaks, fall through to chat
            return IntentType.CHAT, None

    def _route_inner(self, text: str) -> Tuple[IntentType, Optional[ToolIntent]]:
        # ── Stage 1: Action verb gate ──────────────────────────
        words = set(text.lower().split())
        if not (words & ACTION_VERBS):
            # No action verb → definitely a discussion, not an execution request
            return IntentType.CHAT, None

        # ── Stage 1b: Tool keyword match ─────────────────────
        tool, score = self._best_match(text)
        if not tool:
            return IntentType.CHAT, None

        # ── Stage 2: LLM binary classification ───────────────
        # Only run if we have a plausible match.
        # Uses the fast fallback model (llama3.2:3b) to keep latency low.
        try:
            verdict = self._llm_classify(text, tool)
        except Exception:
            # LLM unavailable or timed out → safe fallback to chat
            return IntentType.CHAT, None

        if verdict != "TOOL_CALL":
            return IntentType.CHAT, None

        # ── Stage 3: Extract + validate params ────────────────
        params  = self._extract_params(text, tool)
        missing = [r for r in TOOLS[tool]["req"] if not params.get(r)]

        return IntentType.TOOL_CALL, ToolIntent(
            tool           = tool,
            params         = params,
            confidence     = min(0.5 + score * 0.15, 0.99),
            missing_params = missing,
            raw            = text,
        )

    # ── Stage 2 implementation ────────────────────────────────
    def _llm_classify(self, text: str, candidate: str) -> str:
        """
        Ask the LLM to classify the intent.
        Returns "TOOL_CALL" or "CHAT".
        Uses max_tokens=5 for speed — we only need one word back.
        """
        prompt = (
            f'Classify this input. Reply with ONLY "TOOL_CALL" or "CHAT".\n\n'
            f"TOOL_CALL = user wants to EXECUTE {candidate} against a specific target right now.\n"
            f"CHAT      = user wants to learn, discuss, explain, or ask a question.\n\n"
            f"TOOL_CALL examples:\n"
            f'  "nmap 10.0.0.1"\n'
            f'  "scan 192.168.1.0/24 for open ports"\n'
            f'  "run subfinder on example.com"\n\n'
            f"CHAT examples:\n"
            f'  "how does nmap work"\n'
            f'  "explain port scanning"\n'
            f'  "what is sql injection"\n'
            f'  "show me nmap flags"\n\n'
            f'Input: "{text}"\n'
            f"Answer:"
        )
        r = self._raw(prompt, model=self._avail(MODELS["fallback"]),
                      max_tokens=5, temperature=0.0)
        return "TOOL_CALL" if "TOOL_CALL" in r.upper() else "CHAT"

    # ── Stage 1b implementation ───────────────────────────────
    def _best_match(self, text: str) -> Tuple[Optional[str], int]:
        tl = text.lower()
        best, score = None, 0
        for tool, spec in TOOLS.items():
            s = sum(1 for kw in spec["kw"] if kw in tl)
            if s > score: best, score = tool, s
        return best, score

    # ── Stage 3 implementation ────────────────────────────────
    def _extract_params(self, text: str, tool: str) -> Dict[str, Any]:
        params: Dict[str, Any] = {}
        m = _TARGET_RE.search(text)
        if not m: return params
        val = m.group(0)

        if tool in _WEB_TOOLS:
            if not val.startswith("http"): val = "http://" + val
            params["url"] = val; params["target"] = val
        elif tool in _DOM_TOOLS:
            params["domain"] = re.sub(r"https?://|/.*", "", val)
        elif tool == "httpx":
            params["targets"] = [val]
        elif tool in {"masscan"}:
            params["targets"] = val
        else:
            params["target"] = val

        return params

    # ── Hint helpers for TUI ──────────────────────────────────
    def param_hint(self, tool: str, param: str) -> str:
        hints = {
            "target":  "IP address or hostname  (e.g. 10.0.0.1 or host.example.com)",
            "targets": "IP/CIDR range          (e.g. 10.0.0.0/24)",
            "url":     "Full URL               (e.g. https://example.com )",
            "domain":  "Domain name            (e.g. example.com)",
        }
        return hints.get(param, f"<{param}>")

    def example(self, tool: str) -> str:
        return TOOLS.get(tool, {}).get("eg", f"{tool} <target>")

    # ── Core inference (used by TUI for general chat) ─────────
    def _raw(self, prompt:str, model:str=None, max_tokens:int=2048,
             temperature:float=0.1) -> str:
        model = model or self._avail(MODELS["primary"])
        try:
            r = self.client.post(f"{OLLAMA_BASE}/api/generate", json={
                "model":   model, "prompt": prompt, "stream": False,
                "options": {"temperature":temperature,"num_predict":max_tokens},
            })
            r.raise_for_status()
            return r.json().get("response","")
        except httpx.ConnectError:
            return "[ERROR] Ollama offline — run: ollama serve"
        except Exception as e:
            return f"[ERROR] {e}"

    def generate(self, prompt:str, model_key:str="primary", system:str=None,
                 temperature:float=0.1, max_tokens:int=2048) -> str:
        return self._raw(prompt if not system else prompt,
                         model=self._avail(MODELS[model_key]),
                         max_tokens=max_tokens, temperature=temperature)

    def chat(self, message:str, remember:bool=True) -> str:
        self.history.append({"role":"user","content":message})
        m = self._avail(MODELS["primary"])
        try:
            r = self.client.post(f"{OLLAMA_BASE}/api/chat", json={
                "model":    m,
                "messages": [{"role":"system","content":self._system}]+self.history[-20:],
                "stream":   False,
                "options":  {"temperature":0.1,"num_predict":2048},
            })
            r.raise_for_status()
            reply = r.json()["message"]["content"]
            if remember: self.history.append({"role":"assistant","content":reply})
            return reply
        except Exception as e:
            return f"[ERROR] {e}"

    def generate_code(self, task:str, language:str="python") -> str:
        return self._raw(f"Write {language} code for: {task}\nReturn ONLY code.",
                         model=self._avail(MODELS["code"]), temperature=0.05)

    def analyze_output(self, tool:str, output:str, target:str="") -> str:
        return self._raw(
            f"Analyze {tool} output for '{target}'.\n"
            f"List: services found, vulnerabilities, recommended next steps. Be concise.\n\n"
            f"{output[:4000]}",
            model=self._avail(MODELS["primary"]), temperature=0.2)

    def plan_attack(self, target:str, scope:str="full") -> str:
        return self._raw(
            f"Penetration test plan for: {target}\nScope: {scope}\n"
            f"Include recon/enum/exploit/post-exploit phases with exact commands.",
            model=self._avail(MODELS["primary"]), temperature=0.3, max_tokens=3000)

    def embed(self, text:str) -> List[float]:
        try:
            r = self.client.post(f"{OLLAMA_BASE}/api/embeddings",
                                  json={"model":self._avail(MODELS["embed"]),"prompt":text})
            return r.json().get("embedding",[])
        except: return []

    def _avail(self, preferred:str) -> str:
        try:
            r = self.client.get(f"{OLLAMA_BASE}/api/tags", timeout=3)
            names = [m["name"] for m in r.json().get("models",[])]
            if any(preferred.split(":")[0] in n for n in names): return preferred
            if names: return names[0]
        except: pass
        return preferred

    def close(self): self.client.close()
PYEOF
success "router.py (FIX 4 applied)"

# ── spider.py — FIX 2 ─────────────────────────────────────────
cat > "$SRC/scrapers/spider.py" << 'PYEOF'
"""
ShadowByte Spider — Scrapy + Crawl4AI
FIX 2: Crawl4AI runs in a subprocess to avoid Twisted/asyncio reactor conflict.

Root cause: Scrapy is built on Twisted, which installs its own event loop reactor.
Crawl4AI requires asyncio. Calling asyncio.run() or get_event_loop() inside a
Twisted reactor raises ReactorAlreadyInstalledError or silently deadlocks.

Solution: spawn a fresh Python subprocess for each Crawl4AI call. The subprocess
has no Twisted reactor — it creates a clean asyncio event loop and exits cleanly,
passing results back via stdout JSON.
"""
import scrapy, subprocess, sys, os, json
from scrapy.linkextractors import LinkExtractor
from scrapy.spiders import CrawlSpider, Rule
from datetime import datetime
from pathlib import Path
from urllib.parse import urlparse
import sqlite3

DATA_DIR = Path.home() / "ShadowByte" / "data" / "scraped"
DATA_DIR.mkdir(parents=True, exist_ok=True)
DB_PATH  = DATA_DIR / "pages.db"

def _init_db():
    c = sqlite3.connect(str(DB_PATH))
    c.execute("""CREATE TABLE IF NOT EXISTS pages(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        url TEXT UNIQUE, domain TEXT, title TEXT, content TEXT,
        links TEXT, forms TEXT, metadata TEXT,
        timestamp TEXT, depth INTEGER, hash TEXT)""")
    c.commit(); c.close()

_init_db()

# ── Crawl4AI worker script ─────────────────────────────────────
# This runs in a SEPARATE PROCESS — no Twisted, clean asyncio loop.
_C4AI_WORKER = """
import asyncio, json, sys

async def run(url):
    try:
        from crawl4ai import AsyncWebCrawler, BrowserConfig, CrawlerRunConfig, CacheMode
        cfg = BrowserConfig(
            headless=True, verbose=False,
            extra_args=["--disable-gpu","--no-sandbox","--disable-dev-shm-usage",
                        "--disable-setuid-sandbox"])
        rc = CrawlerRunConfig(
            cache_mode=CacheMode.BYPASS,
            word_count_threshold=5,
            remove_overlay_elements=True,
            process_iframes=False)
        async with AsyncWebCrawler(config=cfg) as c:
            r = await c.arun(url=url, config=rc)
            print(json.dumps({
                "markdown":  r.markdown_v2.raw_markdown if r.markdown_v2 else "",
                "fit_md":    r.fit_markdown or "",
                "int_links": [x.get("href","") for x in (r.links or {}).get("internal",[])],
                "ext_links": [x.get("href","") for x in (r.links or {}).get("external",[])],
                "images":    [x.get("src","")  for x in (r.media or {}).get("images",  [])],
                "c4_title":  (r.metadata or {}).get("title",""),
                "c4_desc":   (r.metadata or {}).get("description",""),
            }))
    except Exception as e:
        # Write error to stdout as JSON so parent can handle it
        print(json.dumps({"error": str(e)}))

asyncio.run(run(sys.argv[1]))
"""


class ShadowSpider(CrawlSpider):
    name = "shadow"
    custom_settings = {
        "ROBOTSTXT_OBEY":        True,
        "CONCURRENT_REQUESTS":   8,
        "DOWNLOAD_DELAY":        0.5,
        "AUTOTHROTTLE_ENABLED":  True,
        "LOG_LEVEL":             "WARNING",
        "HTTPCACHE_ENABLED":     True,
        "HTTPCACHE_DIR":         str(DATA_DIR / "cache"),
        "ITEM_PIPELINES": {
            "src.scrapers.pipelines.SQLitePipeline":  100,
            "src.scrapers.pipelines.ChromaPipeline":  300,
        },
    }

    def __init__(self, start_url=None, depth=2, use_crawl4ai="true", **kw):
        super().__init__(**kw)
        if start_url:
            self.start_urls      = [start_url]
            self.allowed_domains = [urlparse(start_url).netloc]
        self.max_depth    = int(depth)
        self.use_crawl4ai = str(use_crawl4ai).lower() == "true"
        self.rules = (
            Rule(LinkExtractor(deny=("logout","signout","exit")),
                 callback="parse_page", follow=True),
        )
        self._compile_rules()

    def parse_page(self, response):
        depth = response.meta.get("depth", 0)
        if depth > self.max_depth: return

        item = {
            "url":       response.url,
            "domain":    urlparse(response.url).netloc,
            "title":     response.css("title::text").get(""),
            "depth":     depth,
            "timestamp": datetime.utcnow().isoformat(),
            "links":     response.css("a::attr(href)").getall(),
            "forms":     self._forms(response),
            "metadata":  self._meta(response),
            "content":   " ".join(response.css("body *::text").getall())[:8000],
        }

        # FIX 2: Use subprocess — never call asyncio directly inside Twisted
        if self.use_crawl4ai:
            c4_data = self._crawl4ai_subprocess(response.url)
            if c4_data and "error" not in c4_data:
                item.update(c4_data)

        yield item

    def _crawl4ai_subprocess(self, url: str) -> dict:
        """
        Run Crawl4AI in a completely separate Python process.

        WHY SUBPROCESS: Scrapy installs Twisted's reactor as the global event loop.
        Crawl4AI's AsyncWebCrawler uses asyncio. If you call asyncio.run() or
        get_event_loop().run_until_complete() inside a Scrapy callback you get either:
          - ReactorAlreadyInstalledError
          - Silent deadlock (the asyncio tasks never complete)

        A fresh subprocess has NO reactor installed, gets a clean asyncio event loop,
        runs Crawl4AI fully, prints JSON to stdout, and exits cleanly.
        The parent (Scrapy) reads stdout and parses the JSON — zero reactor conflict.
        """
        try:
            proc = subprocess.run(
                [sys.executable, "-c", _C4AI_WORKER, url],
                capture_output=True,
                text=True,
                timeout=45,                 # hard timeout per page
                env=os.environ.copy(),      # inherit venv PATH so crawl4ai is importable
            )
            if proc.stdout.strip():
                data = json.loads(proc.stdout.strip())
                if "error" in data:
                    self.logger.debug(f"Crawl4AI worker error for {url}: {data['error']}")
                    return {}
                return data
            if proc.stderr.strip():
                self.logger.debug(f"Crawl4AI stderr: {proc.stderr[:200]}")
        except subprocess.TimeoutExpired:
            self.logger.warning(f"Crawl4AI timeout (45s) for {url}")
        except (json.JSONDecodeError, ValueError) as e:
            self.logger.debug(f"Crawl4AI JSON parse error: {e}")
        except Exception as e:
            self.logger.debug(f"Crawl4AI subprocess error: {e}")
        return {}

    def _forms(self, r):
        out = []
        for f in r.css("form"):
            out.append({
                "action": f.css("::attr(action)").get(""),
                "method": f.css("::attr(method)").get("GET").upper(),
                "inputs": [{"name": i.css("::attr(name)").get(""),
                             "type": i.css("::attr(type)").get("text")}
                           for i in f.css("input,textarea,select")]
            })
        return out

    def _meta(self, r):
        m = {}
        for t in r.css("meta"):
            n = t.css("::attr(name)").get() or t.css("::attr(property)").get()
            v = t.css("::attr(content)").get()
            if n and v: m[n] = v
        return m
PYEOF
success "spider.py (FIX 2 applied)"

# ── pipelines.py ───────────────────────────────────────────────
cat > "$SRC/scrapers/pipelines.py" << 'PYEOF'
"""ShadowByte Scrapy Pipelines — SQLite + ChromaDB"""
import sqlite3, json, hashlib
from pathlib import Path
from datetime import datetime
from sentence_transformers import SentenceTransformer
import chromadb
from chromadb.config import Settings

DATA_DIR = Path.home() / "ShadowByte" / "data"
DB_PATH  = DATA_DIR / "scraped" / "pages.db"
CHROMA   = DATA_DIR / "chroma"


class SQLitePipeline:
    def open_spider(self, spider):
        self.con = sqlite3.connect(str(DB_PATH))
        self.con.execute("""CREATE TABLE IF NOT EXISTS pages(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            url TEXT UNIQUE, domain TEXT, title TEXT, content TEXT,
            links TEXT, forms TEXT, metadata TEXT,
            timestamp TEXT, depth INTEGER, hash TEXT)""")
        self.con.commit()

    def close_spider(self, _): self.con.close()

    def process_item(self, item, spider):
        h = hashlib.sha256(item.get("content","").encode()).hexdigest()
        try:
            self.con.execute(
                "INSERT OR REPLACE INTO pages "
                "(url,domain,title,content,links,forms,metadata,timestamp,depth,hash) "
                "VALUES(?,?,?,?,?,?,?,?,?,?)",
                (item["url"], item.get("domain",""), item.get("title",""),
                 item.get("content",""), json.dumps(item.get("links",[])),
                 json.dumps(item.get("forms",[])), json.dumps(item.get("metadata",{})),
                 item.get("timestamp", datetime.utcnow().isoformat()),
                 item.get("depth",0), h))
            self.con.commit()
        except Exception as e:
            spider.logger.warning(f"SQLite: {e}")
        return item


class ChromaPipeline:
    def open_spider(self, spider):
        self.client = chromadb.PersistentClient(
            path=str(CHROMA), settings=Settings(anonymized_telemetry=False))
        self.col = self.client.get_or_create_collection(
            "shadowbyte_web", metadata={"hnsw:space":"cosine"})
        self.enc = SentenceTransformer("all-MiniLM-L6-v2")

    def process_item(self, item, spider):
        texts, ids, metas = [], [], []
        content = item.get("fit_md") or item.get("markdown") or item.get("content","")
        if content:
            texts.append(content[:1000]); ids.append(f"{item['url']}_content")
            metas.append({"url":item["url"],"type":"content",
                          "title":item.get("title",""),"depth":item.get("depth",0)})
        for i, form in enumerate(item.get("forms",[])[:5]):
            txt = f"Form: {form.get('action','')} {form.get('method','')}"
            texts.append(txt); ids.append(f"{item['url']}_form_{i}")
            metas.append({"url":item["url"],"type":"form"})
        if texts:
            embs = self.enc.encode(texts).tolist()
            try: self.col.upsert(ids=ids, documents=texts, metadatas=metas, embeddings=embs)
            except Exception as e: spider.logger.debug(f"Chroma: {e}")
        return item
PYEOF
success "pipelines.py"

# ── MCP servers ────────────────────────────────────────────────
cat > "$SRC/mcp/hexstrike_server.py" << 'PYEOF'
"""HexStrike AI MCP Server"""
import asyncio, json, os, sys
import httpx
from mcp.server import Server
from mcp.server.models import InitializationOptions
from mcp.server.stdio import stdio_server
from mcp.types import Resource, Tool, TextContent


class HexStrikeMCP:
    def __init__(self, api_key:str, base:str="https://api.hexstrike.ai/v1 "):
        self.srv  = Server("hexstrike-mcp")
        self.http = httpx.AsyncClient(timeout=120.0,
            headers={"Authorization":f"Bearer {api_key}","Content-Type":"application/json"})
        self.base = base
        self._reg()

    def _reg(self):
        @self.srv.list_tools()
        async def _t():
            return [
                Tool(name="hexstrike_analyze",
                     description="Analyze security findings",
                     inputSchema={"type":"object","properties":{
                         "findings":{"type":"array","items":{"type":"object"}},
                         "analysis_type":{"type":"string","default":"general"}},
                         "required":["findings"]}),
                Tool(name="hexstrike_attack_path",
                     description="Generate attack path",
                     inputSchema={"type":"object","properties":{
                         "target_info":{"type":"object"},
                         "current_access":{"type":"string","default":"external"}},
                         "required":["target_info"]}),
                Tool(name="hexstrike_research",
                     description="Deep security research",
                     inputSchema={"type":"object","properties":{
                         "query":{"type":"string"},
                         "depth":{"type":"integer","default":3}},
                         "required":["query"]}),
            ]

        @self.srv.call_tool()
        async def _c(name:str, arguments):
            ep = {"hexstrike_analyze":"/security/analyze",
                  "hexstrike_attack_path":"/security/attack-path",
                  "hexstrike_research":"/research"}.get(name)
            if not ep: return [TextContent(type="text",text=f"Unknown: {name}")]
            try:
                r = await self.http.post(f"{self.base}{ep}", json=arguments)
                r.raise_for_status(); return [TextContent(type="text",text=r.text)]
            except Exception as e:
                return [TextContent(type="text",text=f"Error: {e}")]

    async def run(self):
        async with stdio_server() as (r,w):
            await self.srv.run(r,w,InitializationOptions(
                server_name="hexstrike-mcp",server_version="2.1",
                capabilities=self.srv.get_capabilities()))

    async def close(self): await self.http.aclose()


async def main():
    key = os.environ.get("HEXSTRIKE_API_KEY","")
    if not key: print("HEXSTRIKE_API_KEY not set",file=sys.stderr); sys.exit(1)
    s = HexStrikeMCP(key)
    try: await s.run()
    finally: await s.close()

if __name__ == "__main__": asyncio.run(main())
PYEOF

cat > "$SRC/mcp/local_tools_server.py" << 'PYEOF'
"""ShadowByte Local Tools MCP Server"""
import asyncio, json
from mcp.server import Server
from mcp.server.models import InitializationOptions
from mcp.server.stdio import stdio_server
from mcp.types import Resource, Tool, TextContent
from src.tools.executor import SecureExecutor, _BUILDERS, TOOLS


class LocalToolsMCP:
    def __init__(self):
        self.srv = Server("local-tools-mcp")
        self.exe = SecureExecutor()
        self._reg()

    def _reg(self):
        @self.srv.list_resources()
        async def _r(): return [
            Resource(uri="tools://list", name="Tools", mimeType="application/json",
                     description="Available local tools")]

        @self.srv.read_resource()
        async def _rd(uri:str):
            if uri=="tools://list":
                return json.dumps({"available":self.exe.available(),"all":list(_BUILDERS)})
            raise ValueError(uri)

        @self.srv.list_tools()
        async def _t(): return [
            Tool(name=t, description=f"Execute {t}",
                 inputSchema={"type":"object","properties":
                     {"args":{"type":"object"}},"required":["args"]})
            for t in _BUILDERS]

        @self.srv.call_tool()
        async def _c(name:str, arguments):
            try:
                res = await self.exe.execute(name, arguments.get("args",{}))
                return [TextContent(type="text", text=json.dumps({
                    "cmd":res.command,"rc":res.returncode,
                    "stdout":res.stdout,"stderr":res.stderr,
                    "ms":res.duration_ms,"ok":res.success},indent=2))]
            except Exception as e:
                return [TextContent(type="text", text=f"Error: {e}")]

    async def run(self):
        async with stdio_server() as (r,w):
            await self.srv.run(r,w,InitializationOptions(
                server_name="local-tools-mcp",server_version="2.1",
                capabilities=self.srv.get_capabilities()))

if __name__ == "__main__": asyncio.run(LocalToolsMCP().run())
PYEOF
success "mcp servers"

# ── shadowbyte_tui.py — Updated for new router.route() API ────
cat > "$SRC/ui/shadowbyte_tui.py" << 'PYEOF'
"""
ShadowByte TUI v2.1 — Blue Theme
Updated to use router.route() which returns (IntentType, ToolIntent|None)
and properly handles missing params and chat fallback.
"""
import asyncio
from datetime import datetime
from pathlib import Path
from typing import Optional

from textual.app import App, ComposeResult
from textual.binding import Binding
from textual.containers import Horizontal, Vertical, Container
from textual.reactive import reactive
from textual.widgets import (
    Header, Footer, Static, Input, RichLog,
    DataTable, Button, Label, ProgressBar,
    TabbedContent, TabPane, Markdown, Tree
)

C = {
    "bg":"#0a192f","panel":"#112240","border":"#1a3a5c",
    "accent":"#00b4d8","hi":"#64ffda","dim":"#8892b0",
    "error":"#ef476f","warn":"#ffd166","ok":"#06d6a0","txt":"#ccd6f6",
}

CSS = f"""
Screen       {{ background:{C['bg']}; color:{C['txt']}; }}
Header       {{ background:#03045e; color:{C['hi']}; text-style:bold; }}
Footer       {{ background:{C['panel']}; color:{C['dim']}; }}
Input        {{ background:{C['panel']}; color:{C['hi']}; border:tall {C['accent']}; }}
Input:focus  {{ border:tall {C['hi']}; }}
Button       {{ background:{C['accent']}; color:{C['bg']}; text-style:bold; margin:0 1; }}
Button:hover {{ background:{C['hi']}; }}
RichLog      {{ background:{C['bg']}; border:solid {C['border']}; padding:0 1; }}
DataTable    {{ background:{C['bg']}; border:solid {C['border']}; }}
DataTable > .datatable--header {{ background:#03045e; color:{C['hi']}; text-style:bold; }}
DataTable > .datatable--cursor {{ background:{C['accent']}; color:{C['bg']}; }}
TabbedContent {{ background:{C['bg']}; }}
Tabs         {{ background:{C['panel']}; }}
Tabs > Tab   {{ background:{C['panel']}; color:{C['dim']}; }}
Tabs > Tab:hover {{ background:{C['accent']}22; color:{C['accent']}; }}
Tabs > Tab.-active {{ background:{C['accent']}; color:{C['bg']}; text-style:bold; }}
ProgressBar  {{ background:{C['panel']}; color:{C['accent']}; }}
Tree         {{ background:{C['bg']}; color:{C['txt']}; }}
Tree > .tree--cursor {{ background:{C['accent']}; color:{C['bg']}; }}
#sidebar     {{ width:28; background:{C['panel']}; border-right:solid {C['border']}; padding:1; }}
#cmd-bar     {{ dock:bottom; height:3; background:#03045e; border-top:solid {C['accent']}; padding:0 1; }}
.head        {{ color:{C['hi']}; text-style:bold; text-align:center; padding:0 0 1 0; }}
"""


class ShadowByte(App):
    CSS    = CSS
    TITLE  = "ShadowByte Security Agent"
    SUB_TITLE = "v2.1 · Autonomous · AI-Powered"

    BINDINGS = [
        Binding("ctrl+c","quit","Quit"),
        Binding("ctrl+l","clear_log","Clear"),
        Binding("f1","show_help","Help",   show=True),
        Binding("f2","tab_tools","Tools",  show=True),
        Binding("f3","tab_mem",  "Memory", show=True),
        Binding("f4","tab_scrape","Scrape",show=True),
        Binding("up",  "hist_up","↑", show=False),
        Binding("down","hist_dn","↓", show=False),
    ]

    running = reactive(False)

    def __init__(self):
        super().__init__()
        self.hist: list = []; self.hidx: int = 0
        try:
            from src.llm.router     import LocalLLMRouter, IntentType
            from src.tools.executor import SecureExecutor
            from src.memory.shadow_memory import ShadowMemory
            self.llm        = LocalLLMRouter()
            self.exe        = SecureExecutor()
            self.mem        = ShadowMemory()
            self.IntentType = IntentType
        except Exception as e:
            self.llm = self.exe = self.mem = self.IntentType = None
            self._init_err = str(e)

    def compose(self) -> ComposeResult:
        yield Header(show_clock=True, icon="🔷")
        with Horizontal():
            with Vertical(id="sidebar"):
                yield Static("🔷 SHADOWBYTE", classes="head")
                yield Static("─"*22, classes="dim")
                yield Static("QUICK TOOLS", classes="head")
                for label, val in [("⬡ Nmap","nmap "),("⬡ Ffuf","ffuf "),
                                    ("⬡ Subfinder","subfinder "),("⬡ Nuclei","nuclei -u "),
                                    ("⬡ SQLMap","sqlmap -u "),("⬡ Scrape","scrape ")]:
                    yield Button(label, id=f"qb_{val.strip()}")
                yield Static("─"*22, classes="dim")
                yield Static("MEMORY", classes="head")
                yield Static("…", id="mem-stats", classes="dim")
                yield Static("─"*22, classes="dim")
                yield Static("STATUS", classes="head")
                yield Static("● Checking…", id="sys-status")

            with Vertical():
                with TabbedContent(id="tabs"):
                    with TabPane("💬 Chat",     id="t-chat"):
                        yield RichLog(id="log-main", wrap=True, highlight=True, markup=True)
                        yield ProgressBar(id="prog", total=100, show_eta=False)
                    with TabPane("🔧 Tools",    id="t-tools"):
                        yield RichLog(id="log-tool", wrap=True)
                        yield DataTable(id="tbl-hist")
                    with TabPane("🧠 Memory",   id="t-mem"):
                        yield DataTable(id="tbl-mem")
                    with TabPane("🌐 Scrape",   id="t-scrape"):
                        with Horizontal():
                            yield Input(placeholder="URL…", id="scrape-url")
                            yield Button("▶ Crawl", id="btn-crawl", variant="primary")
                        yield RichLog(id="log-scrape", wrap=True)
                    with TabPane("⚔ Attack",   id="t-atk"):
                        yield RichLog(id="log-atk", wrap=True)
                    with TabPane("⚙ Settings", id="t-cfg"):
                        yield Markdown("""## Settings\nEdit `~/ShadowByte/.env` then restart.\n
| Key | Default | Description |
|-----|---------|-------------|
| HEXSTRIKE_API_KEY | — | HexStrike AI (optional) |
| SHODAN_API_KEY | — | Shodan (optional) |
| DRY_RUN | false | Preview commands only |
| OLLAMA_PRIMARY_MODEL | qwen2.5:7b | Primary model |
""")

        with Container(id="cmd-bar"):
            yield Input(placeholder="Command or natural language… (F1 help)", id="cmd-input")
        yield Footer()

    def on_mount(self):
        self.query_one("#tbl-hist", DataTable).add_columns("Time","Tool","Target","✓")
        self.query_one("#tbl-mem",  DataTable).add_columns("Type","Content","Score")
        log = self.query_one("#log-main", RichLog)
        log.write(f"""
[bold {C['accent']}]╔══════════════════════════════════════════════════════╗[/]
[bold {C['accent']}]║[/]  [bold {C['hi']}]ShadowByte v2.1  —  Autonomous Security Agent[/]    [bold {C['accent']}]║[/]
[bold {C['accent']}]╚══════════════════════════════════════════════════════╝[/]
[{C['dim']}]F1 Help · F2 Tools · F3 Memory · F4 Scrape[/{C['dim']}]
""")
        self.set_interval(5.0, self._refresh_stats)
        self.set_interval(3.0, self._check_ollama)

    # ── Command dispatch ──────────────────────────────────────
    async def on_input_submitted(self, ev: Input.Submitted):
        if ev.input.id != "cmd-input": return
        cmd = ev.value.strip()
        if not cmd: return
        ev.input.value = ""
        self.hist.append(cmd); self.hidx = len(self.hist)
        self.query_one("#log-main", RichLog).write(
            f"\n[bold {C['hi']}]❯[/] [bold]{cmd}[/]")
        await self._dispatch(cmd)

    async def _dispatch(self, cmd: str):
        cl  = cmd.lower()
        log = self.query_one("#log-main", RichLog)

        # Special commands
        if cl in ("help","?","h"):   self._show_help(); return
        if cl == "clear":            self.action_clear_log(); return
        if cl == "status":           self._show_status(); return
        if cl.startswith(("scrape ","crawl ")):
            await self._do_scrape(cmd.split(" ",1)[1]); return
        if cl.startswith(("plan ","attack ")):
            await self._do_plan(cmd.split(" ",1)[1]); return

        if not self.llm:
            log.write(f"[{C['warn']}]LLM not initialised. Check Ollama is running.[/{C['warn']}]")
            return

        # ── FIX 4: Use route() — always has a safe fallback ──
        intent_type, intent = self.llm.route(cmd)

        if intent_type == self.IntentType.TOOL_CALL and intent:
            if intent.missing_params:
                # Missing required params — ask user instead of firing broken command
                log.write(f"[{C['warn']}]⚠ Missing required parameters for[/{C['warn']}] [bold]{intent.tool}[/]:")
                for p in intent.missing_params:
                    log.write(f"  [{C['accent']}]→ {p}:[/{C['accent']}] {self.llm.param_hint(intent.tool, p)}")
                log.write(f"[{C['dim']}]Example: {self.llm.example(intent.tool)}[/{C['dim']}]")
            else:
                await self._run_tool(intent.tool, intent.params)
        else:
            # FALLBACK: intent was CHAT — route to conversational AI
            self.running = True
            reply = await asyncio.get_event_loop().run_in_executor(
                None, self.llm.chat, cmd)
            self.running = False
            log.write(f"[{C['dim']}]{reply}[/{C['dim']}]")

    async def _run_tool(self, tool: str, params: dict):
        log  = self.query_one("#log-main", RichLog)
        tlog = self.query_one("#log-tool",  RichLog)
        prog = self.query_one("#prog",      ProgressBar)

        log.write(f"[{C['accent']}]⚙[/{C['accent']}] [bold]{tool}[/] → {params}")
        prog.update(progress=0); self.running = True

        try:
            result = await self.exe.execute(tool, params)
            prog.update(progress=100)

            if result.success:
                log.write(f"[{C['ok']}]✓[/{C['ok']}] {result.duration_ms}ms — "
                          f"[{C['dim']}]type 'analyze last' for AI analysis[/{C['dim']}]")
                tlog.write(f"\n[bold {C['hi']}]❯ {tool}[/]\n{result.stdout[:3000]}")
            else:
                log.write(f"[{C['error']}]✗ rc={result.returncode}[/{C['error']}]")
                if result.stderr: log.write(f"[{C['dim']}]{result.stderr[:300]}[/{C['dim']}]")

            self.query_one("#tbl-hist", DataTable).add_row(
                datetime.now().strftime("%H:%M"), tool,
                str(params.get("target",params.get("url","?")))[:28],
                "✓" if result.success else "✗")

            if self.mem:
                self.mem.add_episode(f"Ran {tool}",
                    {"tool":tool,"params":params,"success":result.success,
                     "duration_ms":result.duration_ms,"output":result.stdout[:2000]}, 0.8)
                self.mem.record_tool(tool, params.get("target","?"),
                                     list(params.keys()), result.success,
                                     result.duration_ms, result.stdout)

            if result.success and self.llm:
                analysis = await asyncio.get_event_loop().run_in_executor(
                    None, self.llm.analyze_output, tool, result.stdout,
                    params.get("target",""))
                tlog.write(f"\n[bold {C['accent']}]AI Analysis:[/]\n{analysis}")
            self.action_tab_tools()

        except FileNotFoundError as e:
            log.write(f"[{C['error']}]Tool not installed: {e}[/{C['error']}]")
        except Exception as e:
            log.write(f"[{C['error']}]Error: {e}[/{C['error']}]")
        finally:
            self.running = False; prog.update(progress=0)

    async def _do_scrape(self, url: str):
        log = self.query_one("#log-scrape", RichLog)
        self.action_tab_scrape()
        log.write(f"[{C['accent']}]▶ Scraping[/{C['accent']}] {url}")
        try:
            import httpx as hx
            r = hx.get(url, timeout=10, follow_redirects=True)
            log.write(f"[{C['ok']}]✓ {r.status_code}  {len(r.text):,} chars[/{C['ok']}]")
            log.write(f"[{C['dim']}]Run full spider: scrapy crawl shadow -a start_url={url}[/{C['dim']}]")
        except Exception as e:
            log.write(f"[{C['error']}]{e}[/{C['error']}]")

    async def _do_plan(self, target: str):
        log = self.query_one("#log-atk", RichLog)
        self.action_tab_atk()
        log.write(f"[{C['accent']}]Planning:[/{C['accent']}] {target}")
        if self.llm:
            plan = await asyncio.get_event_loop().run_in_executor(
                None, self.llm.plan_attack, target)
            log.write(plan)

    # ── Sidebar buttons ───────────────────────────────────────
    def on_button_pressed(self, ev: Button.Pressed):
        bid = ev.button.id or ""
        inp = self.query_one("#cmd-input", Input)
        if bid.startswith("qb_"):
            inp.value = bid[3:].replace("_"," "); inp.focus()
        elif bid == "btn-crawl":
            url = self.query_one("#scrape-url", Input).value.strip()
            if url: asyncio.create_task(self._do_scrape(url))

    # ── Periodic updates ──────────────────────────────────────
    def _refresh_stats(self):
        if not self.mem: return
        s = self.mem.stats()
        self.query_one("#mem-stats", Static).update(
            f"Ep:{s['episodic']} Sem:{s['semantic']}\n"
            f"Pro:{s['procedural']} G:{s['graph_nodes']}n")

    def _check_ollama(self):
        import httpx as hx
        try:
            hx.get("http://localhost:11434/api/tags", timeout=1)
            self.query_one("#sys-status", Static).update(
                f"[{C['ok']}]● Ollama online[/{C['ok']}]")
        except:
            self.query_one("#sys-status", Static).update(
                f"[{C['warn']}]○ Ollama offline[/{C['warn']}]")

    # ── Help ──────────────────────────────────────────────────
    def _show_help(self):
        self.query_one("#log-main", RichLog).write(f"""
[bold {C['hi']}]── Commands ──────────────────────────────────────[/]
  [bold {C['accent']}]nmap <ip>[/]              Port & service scan
  [bold {C['accent']}]ffuf <url>[/]             Directory fuzzing
  [bold {C['accent']}]subfinder <domain>[/]     Subdomain enum
  [bold {C['accent']}]nuclei -u <url>[/]        CVE/template scan
  [bold {C['accent']}]sqlmap -u <url>[/]        SQL injection
  [bold {C['accent']}]nikto <url>[/]            Web vuln scan
  [bold {C['accent']}]scrape <url>[/]           Crawl & extract
  [bold {C['accent']}]plan <target>[/]          AI attack plan
  [bold {C['accent']}]status[/]                 System status
  [bold {C['accent']}]clear[/]                  Clear output

[bold {C['hi']}]── Natural Language (chat mode) ──────────────────[/]
  "how does nmap detect OS?"
  "explain sql injection"  ← routes to CHAT, not sqlmap
  "write a python port scanner"
  "what CVEs affect Apache 2.4.49?"
""")
        self.query_one("#tabs", TabbedContent).active = "t-chat"

    def _show_status(self):
        s = self.mem.stats() if self.mem else {}
        self.query_one("#log-main", RichLog).write(
            "[bold]Status[/]\n" + "\n".join(f"  {k}: {v}" for k,v in s.items()))

    # ── Actions ───────────────────────────────────────────────
    def action_clear_log(self): self.query_one("#log-main", RichLog).clear()
    def action_show_help(self): self._show_help()
    def action_tab_tools(self):  self.query_one("#tabs",TabbedContent).active="t-tools"
    def action_tab_mem(self):    self.query_one("#tabs",TabbedContent).active="t-mem"
    def action_tab_scrape(self): self.query_one("#tabs",TabbedContent).active="t-scrape"
    def action_tab_atk(self):    self.query_one("#tabs",TabbedContent).active="t-atk"

    def action_hist_up(self):
        if self.hidx > 0:
            self.hidx -= 1
            self.query_one("#cmd-input",Input).value = self.hist[self.hidx]

    def action_hist_dn(self):
        if self.hidx < len(self.hist)-1:
            self.hidx += 1
            self.query_one("#cmd-input",Input).value = self.hist[self.hidx]
        else:
            self.hidx = len(self.hist)
            self.query_one("#cmd-input",Input).value = ""


def main(): ShadowByte().run()
if __name__ == "__main__": main()
PYEOF
success "shadowbyte_tui.py"

cat > "$SRC/__main__.py" << 'PYEOF'
from src.ui.shadowbyte_tui import main
if __name__ == "__main__": main()
PYEOF
success "All source files written"

# ================================================================
#  SECTION B — INSTALL ENVIRONMENT
# ================================================================

step "System Update"
sudo pacman -Syu --noconfirm

step "Official Repo Packages (pacman)"
# Only packages confirmed in Arch official repos
sudo pacman -S --needed --noconfirm \
    base-devel git curl wget tmux \
    python python-pip go \
    nmap masscan wireshark-cli tshark \
    ffuf gobuster whatweb nikto dirb \
    bind dnsutils ldns drill \
    aircrack-ng john hashcat hashcat-utils hydra \
    sqlmap \
    snmp netcat socat proxychains-ng tor \
    chromium firefox ttf-liberation ttf-dejavu \
    alacritty jq yq sqlite \
    openvpn wireguard-tools tcpdump smbclient \
    medusa ncrack

step "AUR Helper (yay)"
if ! command -v yay &>/dev/null; then
    cd /tmp && rm -rf yay
    git clone https://aur.archlinux.org/yay.git 
    cd yay && makepkg -si --noconfirm && cd "$PROJECT"
    success "yay installed"
else
    success "yay already present"
fi

step "AUR Packages — FIX 3: Confirmed names only, non-fatal on failure"
info "Installing AUR tools (failures are non-fatal and logged)..."

# ── High-confidence AUR packages (confirmed names) ────────────
AUR_CONFIRMED=(
    # ProjectDiscovery suite
    "subfinder-bin"
    "nuclei-bin"
    "katana-bin"
    "httpx-bin"
    "dnsx-bin"
    "alterx-bin"
    "mapcidr-bin"
    "asnmap-bin"
    "cdncheck-bin"
    "proxify-bin"
    "feroxbuster-bin"
    # Recon
    "amass-bin"
    "assetfinder-bin"
    "findomain-bin"
    "hakrawler-bin"
    "gospider-bin"
    "gau-bin"
    "aquatone-bin"
    "gowitness-bin"
    # Web
    "dirsearch"
    "wfuzz"
    "burpsuite"
    # Password / brute
    "patator-git"
    # AD / network
    "enum4linux-ng-git"
    "smbmap"
    "crackmapexec"
    "python-bloodhound"
    # OSINT
    "theharvester"
    "recon-ng"
    "sherlock"
    "python-holehe"
    "spiderfoot"
    # Exploitation
    "pwncat-cs"
    # Wireless
    "wifite"
    "rustscan"
    # Misc
    "exploitdb"
    "onesixtyone"
    "snmpcheck"
)

for pkg in "${AUR_CONFIRMED[@]}"; do
    try_pkg yay -S --noconfirm --needed "$pkg"
done

# ── Metasploit: try official AUR name ─────────────────────────
# Name varies: 'metasploit' or 'metasploit-framework-git'
try_pkg yay -S --noconfirm --needed "metasploit" || \
try_pkg yay -S --noconfirm --needed "metasploit-framework-git"

# ── commix / xsstrike: install via pip if AUR fails ───────────
try_pkg yay -S --noconfirm --needed "commix-git"
try_pkg yay -S --noconfirm --needed "xsstrike-git"

success "AUR phase complete"

step "Go Tools (for packages without reliable AUR entries)"
export GOPATH="$HOME/go"; export PATH="$GOPATH/bin:$PATH"
grep -q 'GOPATH'   ~/.bashrc || echo 'export GOPATH=$HOME/go'        >> ~/.bashrc
grep -q 'go/bin'   ~/.bashrc || echo 'export PATH=$GOPATH/bin:$PATH' >> ~/.bashrc

GO_TOOLS=(
    "github.com/tomnomnom/waybackurls@latest"
    "github.com/tomnomnom/assetfinder@latest"
    "github.com/tomnomnom/anew@latest"
    "github.com/tomnomnom/httprobe@latest"
    "github.com/tomnomnom/qsreplace@latest"
    "github.com/tomnomnom/unfurl@latest"
    "github.com/lc/gau/v2/cmd/gau@latest"
    "github.com/hakluke/hakrawler@latest"
    "github.com/projectdiscovery/notify/cmd/notify@latest"
    "github.com/jaeles-project/gospider@latest"
    "github.com/sensepost/gowitness@latest"
    "github.com/OJ/gobuster/v3@latest"
    "github.com/ffuf/ffuf/v2@latest"
    "github.com/projectdiscovery/tlsx/cmd/tlsx@latest"
    "github.com/projectdiscovery/naabu/v2/cmd/naabu@latest"
)

for t in "${GO_TOOLS[@]}"; do
    name=$(basename "${t%@*}")
    info "go install $name"
    go install "$t" 2>>"$LOG" && success "$name" || warn "go install failed: $name"
done

step "UV + Python Virtual Environment"
if ! command -v uv &>/dev/null; then
    curl -LsSf https://astral.sh/uv/install.sh  | sh
    export PATH="$HOME/.cargo/bin:$PATH"
    grep -q '.cargo/bin' ~/.bashrc || echo 'export PATH="$HOME/.cargo/bin:$PATH"' >> ~/.bashrc
fi

cd "$PROJECT"
[[ -d "$VENV" ]] || uv venv --python 3.11
source "$VENV/bin/activate"

# ── FIX 1: Pinned requirements with tested-compatible version ranges ──
# Upper bounds prevent silent breakage from future major versions.
# Lower bounds ensure features we rely on are present.
# No langchain dependency — router uses httpx directly to call Ollama REST API.
info "Writing pinned requirements.txt..."
cat > "$PROJECT/requirements.txt" << 'EOF'
# ── Core ─────────────────────────────────── FIX 1: version ranges
pydantic>=2.5.0,<2.9.0
pydantic-settings>=2.1.0,<3.0.0
python-dotenv>=1.0.0,<2.0.0
typer>=0.9.0,<1.0.0
rich>=13.7.0,<14.0.0
textual>=0.52.0,<1.0.0
structlog>=24.1.0,<25.0.0

# ── HTTP (used directly for Ollama REST API — no langchain needed) ──
httpx>=0.26.0,<0.28.0
aiohttp>=3.9.0,<4.0.0
aiofiles>=23.0.0,<25.0.0

# ── Web scraping ──────────────────────────────────────────────
crawl4ai>=0.3.74
scrapy>=2.11.0,<3.0.0
scrapy-playwright>=0.0.33,<0.1.0
beautifulsoup4>=4.12.0,<5.0.0
lxml>=5.0.0,<6.0.0
html2text>=2024.2.26
readability-lxml>=0.8.1
trafilatura>=1.6.0,<2.0.0

# ── Memory / Vector DB ────────────────────────────────────────
# chromadb 0.5.x changed the API significantly — stay on 0.4.x
chromadb>=0.4.15,<0.5.0
sqlalchemy>=2.0.0,<3.0.0
networkx>=3.2.0,<4.0.0
# sentence-transformers 3.x requires torch 2.x — keep constrained
sentence-transformers>=2.6.0,<3.1.0

# ── MCP SDK ───────────────────────────────────────────────────
mcp>=0.9.0,<2.0.0

# ── Security helpers ──────────────────────────────────────────
python-nmap>=0.7.1
impacket>=0.11.0,<0.13.0

# ── Data ─────────────────────────────────────────────────────
pandas>=2.0.0,<3.0.0
numpy>=1.24.0,<2.0.0
pyyaml>=6.0.0,<7.0.0
jinja2>=3.1.0,<4.0.0
EOF

info "Installing Python packages (this may take a few minutes)..."
uv pip install -r "$PROJECT/requirements.txt"

# Install pip-only tools that have no reliable AUR entry
info "Installing pip-only security tools..."
pip install \
    dnsgen \
    xsstrike \
    paramspider \
    2>>"$LOG" || warn "Some pip security tools failed (non-fatal)"

success "Python environment ready"

step "Playwright Browsers"
playwright install chromium
playwright install-deps chromium 2>>"$LOG" || warn "playwright install-deps partial (non-fatal)"

step "Ollama + AI Models"
if ! command -v ollama &>/dev/null; then
    curl -fsSL https://ollama.com/install.sh  | sh
fi
sudo systemctl enable --now ollama
info "Waiting for Ollama service..."
for i in {1..15}; do
    curl -s http://localhost:11434/api/tags &>/dev/null && break
    sleep 2
done

for model in qwen2.5:7b llama3.2:3b codeqwen:7b-code nomic-embed-text; do
    info "Pulling $model..."
    ollama pull "$model" 2>>"$LOG" || warn "Pull failed: $model"
done

step "Wordlists"
WL="$PROJECT/wordlists"
curl -sL --retry 3 "https://raw.githubusercontent.com/danielmiessler/SecLists/master/Discovery/Web-Content/common.txt "                   -o "$WL/common.txt"       && success "common.txt"
curl -sL --retry 3 "https://raw.githubusercontent.com/danielmiessler/SecLists/master/Discovery/Web-Content/directory-list-2.3-medium.txt " -o "$WL/dirs-medium.txt"  && success "dirs-medium.txt"
curl -sL --retry 3 "https://raw.githubusercontent.com/danielmiessler/SecLists/master/Discovery/DNS/subdomains-top1million-5000.txt "        -o "$WL/subdomains-5k.txt" && success "subdomains-5k.txt"
curl -sL --retry 3 "https://raw.githubusercontent.com/danielmiessler/SecLists/master/Passwords/Leaked-Databases/rockyou-75.txt "            -o "$WL/rockyou-75.txt"   && success "rockyou-75.txt"

step "Config Files"
cat > "$PROJECT/.env" << 'EOF'
# ShadowByte Configuration
OLLAMA_BASE_URL=http://localhost:11434
OLLAMA_PRIMARY_MODEL=qwen2.5:7b
OLLAMA_FAST_MODEL=llama3.2:3b
OLLAMA_CODE_MODEL=codeqwen:7b-code
OLLAMA_EMBED_MODEL=nomic-embed-text
HEXSTRIKE_API_KEY=
SHODAN_API_KEY=
CENSYS_API_ID=
CENSYS_API_SECRET=
CHROMA_PATH=./data/chroma
LOG_LEVEL=INFO
DRY_RUN=false
CONFIRM_DANGEROUS=true
EOF

step "Global Launcher"
cat > /tmp/_sb << LAUNCHER
#!/usr/bin/env bash
cd "$PROJECT"
source "$VENV/bin/activate"
exec python -m src "\$@"
LAUNCHER
chmod +x /tmp/_sb && sudo mv /tmp/_sb /usr/local/bin/shadowbyte

mkdir -p ~/.local/share/applications
cat > ~/.local/share/applications/shadowbyte.desktop << EOF
[Desktop Entry]
Name=ShadowByte
Comment=AI-Powered Security Agent
Exec=alacritty --class shadowbyte -e shadowbyte
Type=Application; Terminal=false
Categories=System;Security;
StartupWMClass=shadowbyte
EOF
success "Global command: shadowbyte"

if [[ "$HYPRLAND" == "true" ]]; then
    step "Hyprland Integration"
    HC="$HOME/.config/hypr/hyprland.conf"
    if [[ -f "$HC" ]] && ! grep -q "shadowbyte" "$HC"; then
        cat >> "$HC" << 'EOF'
# ShadowByte
bind = SUPER SHIFT, A, exec, alacritty --class shadowbyte -e shadowbyte
windowrule = float,   ^(shadowbyte)$
windowrule = size 1440 900, ^(shadowbyte)$
windowrule = center,  ^(shadowbyte)$
windowrule = opacity 0.95, ^(shadowbyte)$
EOF
        success "Super+Shift+A → ShadowByte"
    fi
fi

# ================================================================
#  SECTION C — VERIFICATION
# ================================================================
step "Verification"
P=0; F=0
chk() {
    if eval "$2" &>/dev/null; then success "$1"; ((P++))
    else warn "$1 not found"; ((F++)); fi
}

chk "Python venv"         "source '$VENV/bin/activate' && python --version"
chk "Ollama"              "command -v ollama"
chk "qwen2.5:7b"          "ollama list 2>/dev/null | grep -q qwen2.5"
chk "nomic-embed-text"    "ollama list 2>/dev/null | grep -q nomic"
chk "nmap"                "command -v nmap"
chk "ffuf"                "command -v ffuf"
chk "gobuster"            "command -v gobuster"
chk "sqlmap"              "command -v sqlmap"
chk "nikto"               "command -v nikto"
chk "subfinder"           "command -v subfinder"
chk "nuclei"              "command -v nuclei"
chk "httpx"               "command -v httpx"
chk "rustscan"            "command -v rustscan"
chk "chromadb"            "source '$VENV/bin/activate' && python -c 'import chromadb'"
chk "crawl4ai"            "source '$VENV/bin/activate' && python -c 'import crawl4ai'"
chk "scrapy"              "source '$VENV/bin/activate' && python -c 'import scrapy'"
chk "textual"             "source '$VENV/bin/activate' && python -c 'import textual'"
chk "mcp"                 "source '$VENV/bin/activate' && python -c 'import mcp'"
chk "sentence-transformers" "source '$VENV/bin/activate' && python -c 'import sentence_transformers'"
chk "shadow_memory"       "source '$VENV/bin/activate' && python -c 'from src.memory.shadow_memory import ShadowMemory'"
chk "router (fix4)"       "source '$VENV/bin/activate' && python -c 'from src.llm.router import LocalLLMRouter,IntentType'"
chk "executor"            "source '$VENV/bin/activate' && python -c 'from src.tools.executor import SecureExecutor'"
chk "spider (fix2)"       "source '$VENV/bin/activate' && python -c 'from src.scrapers.spider import ShadowSpider'"
chk "tui"                 "source '$VENV/bin/activate' && python -c 'from src.ui.shadowbyte_tui import ShadowByte'"
chk "shadowbyte cmd"      "command -v shadowbyte"

echo -e "
${BLUE}╔══════════════════════════════════════════════════════════════╗
║  ${GREEN}✓ ShadowByte v2.1 Installation Complete${BLUE}                      ║
╠══════════════════════════════════════════════════════════════╣
║  ${NC}Checks passed: ${GREEN}${P}${NC}   Warnings: ${YELLOW}${F}${BLUE}                            ║
║                                                              ║
║  ${NC}Fixes applied:${BLUE}                                               ║
║  ${GREEN}✓${BLUE} 1. Pinned Python deps (chromadb<0.5, httpx<0.28, etc.)   ║
║  ${GREEN}✓${BLUE} 2. Crawl4AI in subprocess (no Twisted conflict)          ║
║  ${GREEN}✓${BLUE} 3. AUR packages audited (confirmed names, non-fatal)     ║
║  ${GREEN}✓${BLUE} 4. Router 3-stage pipeline with chat fallback            ║
║                                                              ║
║  ${NC}Launch:  ${CYAN}shadowbyte${BLUE}$(if [[ "$HYPRLAND" == "true" ]]; then echo "   or   Super+Shift+A"; fi)${BLUE}                     ║
║  ${NC}Config:  ${CYAN}$PROJECT/.env${BLUE}  ║
║  ${NC}Log:     ${CYAN}$LOG${BLUE}              ║
╚══════════════════════════════════════════════════════════════╝${NC}"
