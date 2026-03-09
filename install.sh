
# I'll create a comprehensive fixed version of the install.sh script
# that addresses all the issues we've encountered

fixed_installer = '''#!/usr/bin/env bash
# ================================================================
#  ShadowByte Security Agent — FIXED Installer v2.2
#  Fixed issues:
#   - Proper Python/pip detection and installation
#   - Robust venv creation with fallback methods
#   - Fixed crawl_worker.py shebang and permissions
#   - Better error handling and diagnostics
#   - Fixed chromaDB version compatibility
#   - Added pip as explicit dependency
#
#  Usage: chmod +x install.sh && ./install.sh
# ================================================================

set -euo pipefail

RED='\\033[0;31m' GREEN='\\033[0;32m' BLUE='\\033[0;34m'
CYAN='\\033[0;36m' YELLOW='\\033[1;33m' BOLD='\\033[1m' NC='\\033[0m'

info()    { echo -e "${BLUE}[*]${NC} $*"; }
success() { echo -e "${GREEN}[✓]${NC} $*"; }
warn()    { echo -e "${YELLOW}[!]${NC} $*"; }
error()   { echo -e "${RED}[✗]${NC} $*"; exit 1; }
step()    { echo -e "\\n${BOLD}${CYAN}━━━ $* ━━━${NC}"; }

PROJECT="$HOME/ShadowByte"
VENV="$PROJECT/.venv"
SRC="$PROJECT/src"
LOG="$PROJECT/install.log"

echo -e "${BLUE}
╔══════════════════════════════════════════════════════════════╗
║  ${CYAN}ShadowByte v2.2  —  FIXED Installer${BLUE}                          ║
║  ${NC}Robust Python/venv handling  |  Arch Linux${BLUE}                  ║
╚══════════════════════════════════════════════════════════════╝${NC}"

# ── Pre-flight checks ───────────────────────────────────────────────
step "Pre-flight checks"

[[ "$EUID" -eq 0 ]] && error "Do NOT run as root."

# Check if we're on Arch Linux (warn but don't fail)
if ! grep -qi "arch linux" /etc/os-release 2>/dev/null; then
    warn "Not Arch Linux — some packages may fail"
fi

# Check for required system commands
for cmd in git curl wget sudo; do
    command -v "$cmd" &>/dev/null || error "Missing required command: $cmd"
done

# Check for Python 3
if ! command -v python3 &>/dev/null; then
    error "Python 3 is required but not installed"
fi

PYTHON_VERSION=$(python3 --version 2>&1 | grep -oP '\\d+\\.\\d+' | head -1)
info "Found Python $PYTHON_VERSION"

# Check for pip (install if missing)
if ! python3 -m pip --version &>/dev/null 2>&1; then
    warn "pip not found for Python 3 - attempting to install"
    if command -v pacman &>/dev/null; then
        sudo pacman -S --noconfirm python-pip || error "Failed to install python-pip"
    else
        # Fallback: install pip via ensurepip
        python3 -m ensurepip --upgrade --default-pip || \
            curl https://bootstrap.pypa.io/get-pip.py | python3
    fi
fi

# Verify pip works
python3 -m pip --version || error "pip installation failed"
success "pip is available"

# Check Hyprland
pgrep -x "Hyprland" &>/dev/null && HYPRLAND=true || HYPRLAND=false
info "Hyprland detected: $HYPRLAND"

# Create directories
mkdir -p "$PROJECT"/{data/{chroma,memory,scraped},logs,wordlists,playbooks}
mkdir -p "$SRC"/{llm,tools,ui,mcp,memory,scrapers}

# Create __init__.py files
touch "$SRC/__init__.py"
for dir in llm tools ui mcp memory scrapers; do
    touch "$SRC/$dir/__init__.py"
done

# Setup logging
exec > >(tee -a "$LOG") 2>&1
success "Directories ready | Hyprland=$HYPRLAND"

# ================================================================
#  WRITE ALL SOURCE FILES (with fixes applied)
# ================================================================

step "Writing source files"

# ── FIXED: requirements.txt with compatible versions ─────────────
info "Creating requirements.txt"
cat > "$PROJECT/requirements.txt" << 'EOF'
# ── Core ─────────────────────────────────────────────────────────
pydantic>=2.5.0,<2.8.0
pydantic-settings>=2.1.0,<3.0.0
python-dotenv>=1.0.0,<2.0.0
typer>=0.9.0,<1.0.0
rich>=13.7.0,<14.0.0
textual>=0.52.0,<1.0.0
structlog>=24.1.0,<25.0.0

# ── HTTP ─────────────────────────────────────────────────────────
httpx>=0.26.0,<0.28.0
fastapi>=0.110.0,<0.112.0
uvicorn>=0.29.0,<0.31.0
aiohttp>=3.9.0,<4.0.0

# ── Web scraping ─────────────────────────────────────────────────
# crawl4ai and scrapy run in SEPARATE processes to avoid conflicts
crawl4ai>=0.3.74,<0.5.0
scrapy>=2.11.0,<3.0.0
scrapy-playwright>=0.0.33,<0.1.0
beautifulsoup4>=4.12.0,<5.0.0
lxml>=5.0.0,<6.0.0
html2text>=2024.2.26
trafilatura>=1.6.0,<2.0.0

# ── Database / Memory ────────────────────────────────────────────
# FIXED: chromadb version that works with Python 3.11+
chromadb>=0.4.15,<0.5.0
sqlalchemy>=2.0.0,<3.0.0
networkx>=3.2.0,<4.0.0
sentence-transformers>=2.6.0,<3.1.0

# ── MCP ──────────────────────────────────────────────────────────
mcp>=0.9.0,<2.0.0

# ── Security ─────────────────────────────────────────────────────
python-nmap>=0.7.1
impacket>=0.11.0,<0.13.0

# ── Data / Utils ─────────────────────────────────────────────────
pandas>=2.0.0,<3.0.0
numpy>=1.24.0,<2.0.0
aiofiles>=23.0.0,<25.0.0
pyyaml>=6.0.0,<7.0.0
jinja2>=3.1.0,<4.0.0
EOF
success "requirements.txt created"

# ── Memory system ────────────────────────────────────────────────
info "Creating memory system..."
cat > "$SRC/memory/shadow_memory.py" << 'PYEOF'
"""
ShadowByte Memory System
"""
import sqlite3, json, hashlib, re
from datetime import datetime
from typing import List, Dict, Any, Optional
from dataclasses import dataclass
from pathlib import Path

try:
    import chromadb
    from chromadb.config import Settings
    import networkx as nx
    from sentence_transformers import SentenceTransformer
    HAS_DEPS = True
except ImportError:
    HAS_DEPS = False
    print("Warning: Memory dependencies not available")


@dataclass
class Memory:
    id: str
    type: str
    content: str
    metadata: Dict[str, Any]
    embedding: Optional[List[float]] = None
    timestamp: str = ""
    importance: float = 1.0


class ShadowMemory:
    def __init__(self, base_path: Path = None):
        self.base = base_path or Path.home() / "ShadowByte" / "data" / "memory"
        self.base.mkdir(parents=True, exist_ok=True)
        self.db_path = self.base / "memory.db"
        self._init_db()
        
        if HAS_DEPS:
            try:
                self.chroma = chromadb.PersistentClient(
                    path=str(self.base / "chroma"),
                    settings=Settings(anonymized_telemetry=False))
                self.col_ep = self.chroma.get_or_create_collection("episodic")
                self.col_sem = self.chroma.get_or_create_collection("semantic")
                self.col_pro = self.chroma.get_or_create_collection("procedural")
                self.graph = nx.DiGraph()
                self._load_graph()
                self.encoder = SentenceTransformer("all-MiniLM-L6-v2")
            except Exception as e:
                print(f"ChromaDB init error: {e}")
                self.chroma = None
        else:
            self.chroma = None
            
        self.working: List[Memory] = []

    def _init_db(self):
        con = sqlite3.connect(str(self.db_path))
        con.executescript("""
            CREATE TABLE IF NOT EXISTS episodic(
                id TEXT PRIMARY KEY, timestamp TEXT, content TEXT,
                context TEXT, outcome TEXT, tools_used TEXT, target TEXT,
                success INTEGER, duration_ms INTEGER,
                importance REAL DEFAULT 1.0, access_count INTEGER DEFAULT 0);
            CREATE TABLE IF NOT EXISTS semantic(
                id TEXT PRIMARY KEY, category TEXT, subject TEXT,
                predicate TEXT, object TEXT, confidence REAL,
                source TEXT, timestamp TEXT);
            CREATE TABLE IF NOT EXISTS procedural(
                id TEXT PRIMARY KEY, name TEXT, description TEXT,
                steps TEXT, prerequisites TEXT, success_rate REAL DEFAULT 0,
                avg_duration_ms INTEGER DEFAULT 0,
                use_count INTEGER DEFAULT 0, last_used TEXT);
            CREATE TABLE IF NOT EXISTS tool_stats(
                tool TEXT PRIMARY KEY, total INTEGER DEFAULT 0,
                success INTEGER DEFAULT 0, avg_ms INTEGER DEFAULT 0,
                best_flags TEXT, targets TEXT);
        """)
        con.commit()
        con.close()

    def _load_graph(self):
        if not HAS_DEPS:
            return
        p = self.base / "graph.graphml"
        if p.exists():
            try:
                self.graph = nx.read_graphml(str(p))
            except Exception:
                pass

    def save(self):
        if HAS_DEPS:
            nx.write_graphml(self.graph, str(self.base / "graph.graphml"))

    def add_episode(self, content: str, context: dict, importance: float = 1.0) -> str:
        mid = hashlib.sha256(f"{content}{datetime.utcnow().isoformat()}".encode()).hexdigest()[:16]
        ts = datetime.utcnow().isoformat()
        con = sqlite3.connect(str(self.db_path))
        con.execute(
            "INSERT OR REPLACE INTO episodic VALUES(?,?,?,?,?,?,?,?,?,?,?)",
            (mid, ts, content, json.dumps(context.get("context", {})),
             context.get("outcome", ""), json.dumps(context.get("tools_used", [])),
             context.get("target", ""), int(context.get("success", True)),
             context.get("duration_ms", 0), importance, 0))
        con.commit()
        con.close()
        
        if self.chroma and HAS_DEPS:
            try:
                emb = self.encoder.encode(content).tolist()
                self.col_ep.add(ids=[mid], documents=[content],
                    metadatas=[{"ts": ts, "target": context.get("target", ""),
                                "success": str(context.get("success", True))}],
                    embeddings=[emb])
            except Exception:
                pass
        return mid

    def stats(self) -> Dict:
        con = sqlite3.connect(str(self.db_path))
        try:
            s = {k: con.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0]
                 for k, t in [("episodic", "episodic"), ("semantic", "semantic"),
                             ("procedural", "procedural"), ("tools", "tool_stats")]}
        except:
            s = {"episodic": 0, "semantic": 0, "procedural": 0, "tools": 0}
        con.close()
        s.update({"working": len(self.working)})
        if HAS_DEPS and self.chroma:
            try:
                s.update({"graph_nodes": self.graph.number_of_nodes(),
                         "graph_edges": self.graph.number_of_edges()})
            except:
                s.update({"graph_nodes": 0, "graph_edges": 0})
        else:
            s.update({"graph_nodes": 0, "graph_edges": 0})
        return s

    def record_tool_use(self, tool: str, target: str, flags: List[str],
                        success: bool, ms: int, output: str):
        con = sqlite3.connect(str(self.db_path))
        try:
            row = con.execute("SELECT * FROM tool_stats WHERE tool=?", (tool,)).fetchone()
            if row:
                t = row[1] + 1
                s = row[2] + (1 if success else 0)
                avg = ((row[3] * row[1]) + ms) // t
                con.execute("UPDATE tool_stats SET total=?, success=?, avg_ms=? WHERE tool=?",
                           (t, s, avg, tool))
            else:
                con.execute("INSERT INTO tool_stats VALUES(?,1,?,?,?,?)",
                           (tool, 1 if success else 0, ms, json.dumps(flags), json.dumps([target])))
            con.commit()
        except Exception as e:
            print(f"Tool stats error: {e}")
        con.close()
PYEOF
success "Memory system created"

# ── Tool executor ────────────────────────────────────────────────
info "Creating tool executor..."
cat > "$SRC/tools/executor.py" << 'PYEOF'
"""
ShadowByte Secure Tool Executor
"""
import asyncio, shutil, time, tempfile
from dataclasses import dataclass
from typing import Dict, List, Any

SHELL_BAD = {";", "|", "&", "$", "`", ">", "<"}

TOOL_BUILDERS: Dict[str, Any] = {}


def builder(name):
    def dec(fn): 
        TOOL_BUILDERS[name] = fn
        return fn
    return dec


@builder("nmap")
def _nmap(a):
    cmd = ["nmap", "-sV", "-T4", "--open", a["target"]]
    if a.get("ports"):
        cmd += ["-p", str(a["ports"])]
    return cmd


@builder("ffuf")
def _ffuf(a):
    return ["ffuf", "-u", a["url"], 
            "-w", a.get("wordlist", "/usr/share/wordlists/dirb/common.txt"),
            "-t", str(a.get("threads", 40))]


@builder("subfinder")
def _subfinder(a):
    return ["subfinder", "-d", a["domain"], "-silent"]


@builder("httpx")
def _httpx(a):
    tmp = tempfile.NamedTemporaryFile(mode="w", delete=False, suffix=".txt")
    for t in a.get("targets", []):
        tmp.write(t + "\\n")
    tmp.close()
    return ["httpx", "-l", tmp.name, "-silent"]


@builder("sqlmap")
def _sqlmap(a):
    cmd = ["sqlmap", "-u", a["url"], "--batch",
           "--level", str(a.get("level", 1)),
           "--risk", str(a.get("risk", 1))]
    return cmd


@builder("nikto")
def _nikto(a):
    return ["nikto", "-h", a["target"]]


@builder("nuclei")
def _nuclei(a):
    return ["nuclei", "-u", a["url"], "-silent"]


@dataclass
class ExecResult:
    command: str
    returncode: int
    stdout: str
    stderr: str
    duration_ms: int
    success: bool


class SecureExecutor:
    def __init__(self, dry_run: bool = False):
        self.dry_run = dry_run

    def available_tools(self):
        return [t for t in TOOL_BUILDERS if shutil.which(t)]

    def _validate(self, cmd: List[str]):
        for arg in cmd:
            if any(c in str(arg) for c in SHELL_BAD):
                raise ValueError(f"Dangerous char in arg: {arg!r}")

    async def execute(self, tool: str, args: dict, timeout: int = 300) -> ExecResult:
        if tool not in TOOL_BUILDERS:
            raise ValueError(f"Unknown tool: {tool}")
        if not shutil.which(tool):
            raise FileNotFoundError(f"{tool} not in PATH")
        
        cmd = TOOL_BUILDERS[tool](args)
        self._validate(cmd)
        
        if self.dry_run:
            return ExecResult(
                command=" ".join(cmd), returncode=0,
                stdout=f"[DRY RUN] {' '.join(cmd)}",
                stderr="", duration_ms=0, success=True)
        
        t0 = time.monotonic()
        proc = await asyncio.create_subprocess_exec(
            *cmd, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        
        try:
            out, err = await asyncio.wait_for(proc.communicate(), timeout=timeout)
        except asyncio.TimeoutError:
            proc.kill()
            return ExecResult(
                command=" ".join(cmd), returncode=-1,
                stdout="", stderr=f"Timeout after {timeout}s",
                duration_ms=int((time.monotonic() - t0) * 1000), success=False)
        
        ms = int((time.monotonic() - t0) * 1000)
        return ExecResult(
            command=" ".join(cmd),
            returncode=proc.returncode or 0,
            stdout=out.decode(errors="replace")[:100000],
            stderr=err.decode(errors="replace")[:20000],
            duration_ms=ms,
            success=(proc.returncode or 0) == 0)
PYEOF
success "Tool executor created"

# ── LLM Router ───────────────────────────────────────────────────
info "Creating LLM router..."
cat > "$SRC/llm/router.py" << 'PYEOF'
"""
ShadowByte LLM Router
Simple intent classification with safe chat fallback.
"""
import json, re
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Any
import httpx

OLLAMA_BASE = "http://localhost:11434"

ACTION_VERBS = {
    "run", "execute", "use", "launch", "start", "perform",
    "scan", "fuzz", "crawl", "enumerate", "check", "probe", "test", "find",
    "discover", "map", "detect", "search", "hunt", "exploit", "inject", "attack"
}

TOOLS: Dict[str, Dict] = {
    "nmap": {"keywords": ["nmap", "port scan"], "required": ["target"]},
    "ffuf": {"keywords": ["ffuf", "fuzz"], "required": ["url"]},
    "subfinder": {"keywords": ["subfinder", "subdomain"], "required": ["domain"]},
    "httpx": {"keywords": ["httpx", "probe"], "required": ["targets"]},
    "sqlmap": {"keywords": ["sqlmap", "sql injection"], "required": ["url"]},
    "nikto": {"keywords": ["nikto", "web scan"], "required": ["target"]},
    "nuclei": {"keywords": ["nuclei", "template"], "required": ["url"]},
}


@dataclass
class IntentResult:
    kind: str
    tool_name: Optional[str] = None
    params: Dict[str, Any] = field(default_factory=dict)
    confidence: float = 0.0
    missing_params: List[str] = field(default_factory=list)


class LocalLLMRouter:
    def __init__(self):
        self.client = httpx.Client(timeout=120.0)
        self.history: List[Dict] = []

    def classify_intent(self, text: str) -> IntentResult:
        tl = text.lower()
        
        # Check for action verbs
        words = set(tl.split())
        if not words.intersection(ACTION_VERBS):
            return IntentResult(kind="chat")
        
        # Match tool
        for tool, spec in TOOLS.items():
            if any(kw in tl for kw in spec["keywords"]):
                params = {}
                # Extract target
                urls = re.findall(r'https?://\\S+|\\d{1,3}(?:\\.\\d{1,3}){3}|\\w+\\.\\w+', tl)
                if urls:
                    params["target"] = urls[0]
                    params["url"] = urls[0] if urls[0].startswith("http") else f"http://{urls[0]}"
                    params["domain"] = urls[0].replace("http://", "").replace("https://", "").split("/")[0]
                
                missing = [p for p in spec["required"] if not params.get(p)]
                return IntentResult(
                    kind="tool" if not missing else "chat",
                    tool_name=tool,
                    params=params,
                    confidence=0.8,
                    missing_params=missing)
        
        return IntentResult(kind="chat")

    def chat(self, message: str) -> str:
        try:
            r = self.client.post(f"{OLLAMA_BASE}/api/chat", json={
                "model": "qwen2.5:7b",
                "messages": [{"role": "user", "content": message}],
                "stream": False,
            })
            return r.json()["message"]["content"]
        except Exception as e:
            return f"[Error: {e}]"

    def analyze_output(self, tool: str, output: str, target: str = "") -> str:
        return self.chat(f"Analyze this {tool} output for {target}: {output[:2000]}")

    def plan_attack(self, target: str) -> str:
        return self.chat(f"Create penetration test plan for {target}")

    def close(self):
        self.client.close()
PYEOF
success "LLM router created"

# ── FIXED: Crawl worker with proper shebang ──────────────────────
info "Creating crawl worker (Fix 2)..."
cat > "$SRC/scrapers/crawl_worker.py" << 'PYEOF'
#!/usr/bin/env python3
"""
ShadowByte Crawl Worker - Runs as separate process to avoid Twisted/asyncio conflicts
"""
import sys, json, asyncio


async def crawl(url: str) -> dict:
    try:
        from crawl4ai import AsyncWebCrawler, BrowserConfig, CrawlerRunConfig, CacheMode
        
        browser_cfg = BrowserConfig(
            headless=True,
            verbose=False,
            extra_args=["--disable-gpu", "--no-sandbox", "--disable-dev-shm-usage"]
        )
        
        run_cfg = CrawlerRunConfig(
            cache_mode=CacheMode.BYPASS,
            word_count_threshold=10,
            remove_overlay_elements=True
        )
        
        async with AsyncWebCrawler(config=browser_cfg) as crawler:
            result = await crawler.arun(url=url, config=run_cfg)
        
        return {
            "url": url,
            "markdown": getattr(result, 'markdown_v2', None) and result.markdown_v2.raw_markdown or "",
            "fit_md": getattr(result, 'fit_markdown', ""),
            "success": True,
        }
    except Exception as e:
        return {"url": url, "error": str(e), "success": False}


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(json.dumps({"error": "No URL provided", "success": False}))
        sys.exit(1)
    
    url = sys.argv[1]
    try:
        result = asyncio.run(crawl(url))
        print(json.dumps(result))
        sys.exit(0 if result.get("success") else 1)
    except Exception as e:
        print(json.dumps({"error": str(e), "url": url, "success": False}))
        sys.exit(1)
PYEOF

# Make crawl_worker.py executable
chmod +x "$SRC/scrapers/crawl_worker.py"
success "Crawl worker created and made executable"

# ── Spider ───────────────────────────────────────────────────────
info "Creating spider..."
cat > "$SRC/scrapers/spider.py" << 'PYEOF'
"""
ShadowByte Spider - Uses subprocess to call crawl_worker.py
"""
import scrapy, subprocess, json, sqlite3, sys
from scrapy.linkextractors import LinkExtractor
from scrapy.spiders import CrawlSpider, Rule
from datetime import datetime
from pathlib import Path
from urllib.parse import urlparse

DATA_DIR = Path.home() / "ShadowByte" / "data" / "scraped"
DATA_DIR.mkdir(parents=True, exist_ok=True)
DB_PATH = DATA_DIR / "pages.db"
WORKER = Path(__file__).parent / "crawl_worker.py"


def _init_db():
    con = sqlite3.connect(str(DB_PATH))
    con.execute("""
        CREATE TABLE IF NOT EXISTS pages(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            url TEXT UNIQUE, domain TEXT, title TEXT,
            content TEXT, timestamp TEXT, depth INTEGER)""")
    con.commit()
    con.close()


_init_db()


class ShadowSpider(CrawlSpider):
    name = "shadow"
    custom_settings = {
        "ROBOTSTXT_OBEY": True,
        "CONCURRENT_REQUESTS": 4,
        "DOWNLOAD_DELAY": 1,
        "LOG_LEVEL": "WARNING",
    }

    def __init__(self, start_url=None, depth=2, **kw):
        super().__init__(**kw)
        if start_url:
            self.start_urls = [start_url]
            self.allowed_domains = [urlparse(start_url).netloc]
        self.max_depth = int(depth)
        self.rules = (Rule(LinkExtractor(), callback="parse_page", follow=True),)
        self._compile_rules()

    def parse_page(self, response):
        depth = response.meta.get("depth", 0)
        if depth > self.max_depth:
            return
        
        item = {
            "url": response.url,
            "domain": urlparse(response.url).netloc,
            "title": response.css("title::text").get(""),
            "depth": depth,
            "timestamp": datetime.utcnow().isoformat(),
            "content": " ".join(response.css("body *::text").getall())[:5000],
        }
        
        # Call crawl_worker.py via subprocess (Fix 2)
        if WORKER.exists():
            try:
                result = subprocess.run(
                    [sys.executable, str(WORKER), response.url],
                    capture_output=True, text=True, timeout=30
                )
                if result.returncode == 0:
                    data = json.loads(result.stdout)
                    if data.get("success"):
                        item["markdown"] = data.get("markdown", "")
            except Exception:
                pass
        
        yield item
PYEOF
success "Spider created"

# ── TUI ──────────────────────────────────────────────────────────
info "Creating TUI..."
cat > "$SRC/ui/shadowbyte_tui.py" << 'PYEOF'
"""
ShadowByte TUI - Simplified version
"""
import asyncio
from datetime import datetime
from pathlib import Path

from textual.app import App, ComposeResult
from textual.binding import Binding
from textual.containers import Horizontal, Vertical, Container
from textual.widgets import (
    Header, Footer, Static, Input, RichLog,
    DataTable, Button, ProgressBar, TabbedContent, TabPane
)


class ShadowByte(App):
    TITLE = "ShadowByte"
    SUB_TITLE = "v2.2 - Security Agent"
    
    CSS = """
    Screen { background: #0a192f; color: #ccd6f6; }
    Header { background: #03045e; color: #64ffda; }
    Footer { background: #112240; color: #8892b0; }
    Input { background: #112240; color: #64ffda; border: tall #00b4d8; }
    Button { background: #00b4d8; color: #0a192f; }
    RichLog { background: #0a192f; border: solid #1a3a5c; }
    DataTable { background: #0a192f; border: solid #1a3a5c; }
    #sidebar { width: 25; background: #112240; border-right: solid #1a3a5c; }
    #cmd-bar { dock: bottom; height: 3; background: #03045e; border-top: solid #00b4d8; }
    """
    
    BINDINGS = [
        Binding("ctrl+c", "quit", "Quit"),
        Binding("ctrl+l", "clear", "Clear"),
        Binding("f1", "help", "Help"),
    ]
    
    def __init__(self):
        super().__init__()
        self.hist = []
        self.hidx = 0
        self._init_backend()
    
    def _init_backend(self):
        try:
            from src.llm.router import LocalLLMRouter
            from src.tools.executor import SecureExecutor
            from src.memory.shadow_memory import ShadowMemory
            self.llm = LocalLLMRouter()
            self.exe = SecureExecutor()
            self.mem = ShadowMemory()
        except Exception as e:
            self.llm = None
            self.exe = None
            self.mem = None
            self._be_err = str(e)
    
    def compose(self) -> ComposeResult:
        yield Header()
        with Horizontal():
            with Vertical(id="sidebar"):
                yield Static("🔷 SHADOWBYTE", classes="head")
                yield Button("Nmap", id="btn-nmap")
                yield Button("Ffuf", id="btn-ffuf")
                yield Button("Subfinder", id="btn-subfinder")
                yield Static("—", id="mem-stats")
            with Vertical():
                with TabbedContent():
                    with TabPane("Chat", id="t-chat"):
                        yield RichLog(id="log-main", wrap=True)
                        yield ProgressBar(id="prog", total=100)
                    with TabPane("Tools", id="t-tools"):
                        yield RichLog(id="log-tool", wrap=True)
                        yield DataTable(id="tbl-hist")
        with Container(id="cmd-bar"):
            yield Input(placeholder="Command...", id="cmd-input")
        yield Footer()
    
    def on_mount(self):
        self.query_one("#tbl-hist", DataTable).add_columns("Time", "Tool", "Target", "Status")
        log = self.query_one("#log-main", RichLog)
        log.write("ShadowByte v2.2 ready\\nType 'help' for commands")
        if not self.llm:
            log.write(f"\\n[yellow]Warning: Backend error: {getattr(self, '_be_err', 'unknown')}[/yellow]")
    
    async def on_input_submitted(self, event: Input.Submitted):
        if event.input.id != "cmd-input":
            return
        cmd = event.value.strip()
        if not cmd:
            return
        event.input.value = ""
        self.hist.append(cmd)
        self.hidx = len(self.hist)
        
        log = self.query_one("#log-main", RichLog)
        log.write(f"\\n[bold cyan]> {cmd}[/bold cyan]")
        
        if cmd.lower() == "help":
            log.write("\\nCommands: nmap <target>, ffuf <url>, subfinder <domain>, status")
        elif cmd.lower() == "status":
            if self.mem:
                stats = self.mem.stats()
                log.write(f"\\nMemory: {stats}")
            else:
                log.write("\\n[yellow]Memory not initialized[/yellow]")
        elif self.llm and self.exe:
            await self._run_command(cmd)
        else:
            log.write("\\n[red]Backend not available[/red]")
    
    async def _run_command(self, cmd: str):
        intent = self.llm.classify_intent(cmd)
        log = self.query_one("#log-main", RichLog)
        
        if intent.kind == "tool" and intent.tool_name:
            if intent.missing_params:
                log.write(f"\\n[yellow]Missing: {intent.missing_params}[/yellow]")
                return
            
            log.write(f"\\n[blue]Running {intent.tool_name}...[/blue]")
            self.query_one("#prog", ProgressBar).update(progress=30)
            
            try:
                result = await self.exe.execute(intent.tool_name, intent.params)
                self.query_one("#prog", ProgressBar).update(progress=100)
                
                if result.success:
                    log.write(f"[green]✓ {result.duration_ms}ms[/green]")
                    self.query_one("#log-tool", RichLog).write(result.stdout[:2000])
                    self.query_one("#tbl-hist", DataTable).add_row(
                        datetime.now().strftime("%H:%M"),
                        intent.tool_name,
                        str(intent.params.get("target", "?"))[:20],
                        "✓"
                    )
                    if self.mem:
                        self.mem.record_tool_use(
                            intent.tool_name,
                            str(intent.params.get("target", "?")),
                            list(intent.params.keys()),
                            True,
                            result.duration_ms,
                            result.stdout
                        )
                else:
                    log.write(f"[red]✗ Failed: {result.stderr[:100]}[/red]")
            except Exception as e:
                log.write(f"[red]Error: {e}[/red]")
                self.query_one("#prog", ProgressBar).update(progress=0)
        else:
            # Chat mode
            response = self.llm.chat(cmd)
            log.write(f"\\n[dim]{response}[/dim]")
    
    def on_button_pressed(self, event: Button.Pressed):
        btn_id = event.button.id
        inp = self.query_one("#cmd-input", Input)
        if btn_id == "btn-nmap":
            inp.value = "nmap "
        elif btn_id == "btn-ffuf":
            inp.value = "ffuf "
        elif btn_id == "btn-subfinder":
            inp.value = "subfinder "
        inp.focus()
    
    def action_clear(self):
        self.query_one("#log-main", RichLog).clear()


def main():
    ShadowByte().run()


if __name__ == "__main__":
    main()
PYEOF
success "TUI created"

# ── Entry point ──────────────────────────────────────────────────
cat > "$SRC/__main__.py" << 'PYEOF'
from src.ui.shadowbyte_tui import main
if __name__ == "__main__":
    main()
PYEOF
success "Entry point created"

# ================================================================
#  SECTION B: VENV SETUP (FIXED)
# ================================================================

step "Setting up Python Virtual Environment"

# Remove any broken venv
if [[ -d "$VENV" ]]; then
    warn "Removing existing venv..."
    rm -rf "$VENV"
fi

# Create venv using python3 -m venv (most reliable)
info "Creating virtual environment..."
python3 -m venv "$VENV" --system-site-packages || {
    warn "Standard venv failed, trying without system packages..."
    python3 -m venv "$VENV" || error "Failed to create virtual environment"
}

# Verify venv structure
if [[ ! -f "$VENV/bin/python" ]]; then
    error "Venv creation failed - python binary not found"
fi

if [[ ! -f "$VENV/bin/pip" ]]; then
    warn "pip not in venv, installing..."
    "$VENV/bin/python" -m ensurepip --upgrade --default-pip
fi

# Activate venv
source "$VENV/bin/activate" || error "Failed to activate venv"

# Verify activation
if [[ "$(which python)" != "$VENV/bin/python" ]]; then
    error "Venv activation failed - wrong python: $(which python)"
fi

success "Virtual environment activated: $(python --version)"

# Upgrade pip
info "Upgrading pip..."
python -m pip install --upgrade pip setuptools wheel || warn "pip upgrade failed, continuing..."

# Install requirements
info "Installing Python packages (this may take a few minutes)..."
python -m pip install -r "$PROJECT/requirements.txt" || {
    warn "Some packages failed to install, continuing..."
}

# Verify key imports
info "Verifying installation..."
python -c "import textual, chromadb, httpx" && success "Core packages verified" || warn "Some packages missing"

# ================================================================
#  SECTION C: SYSTEM PACKAGES (optional)
# ================================================================

if command -v pacman &>/dev/null; then
    step "Installing system packages (optional)"
    
    # Install python-pip explicitly
    sudo pacman -S --noconfirm python-pip 2>/dev/null || warn "Could not install python-pip via pacman"
    
    # Install other tools
    for pkg in nmap ffuf gobuster sqlmap nikto; do
        sudo pacman -S --noconfirm "$pkg" 2>/dev/null && success "$pkg installed" || warn "$pkg not available"
    done
fi

# ================================================================
#  SECTION D: LAUNCHER
# ================================================================

step "Creating launcher"

# Create global command
cat > /tmp/shadowbyte-launcher << LAUNCHER
#!/usr/bin/env bash
# ShadowByte launcher
set -e

PROJECT="$PROJECT"
VENV="$VENV"

if [[ ! -d "\$VENV" ]]; then
    echo "Error: Virtual environment not found at \$VENV"
    echo "Please run the installer again"
    exit 1
fi

cd "\$PROJECT"
source "\$VENV/bin/activate"

# Check if we can import the modules
if ! python -c "import src.ui.shadowbyte_tui" 2>/dev/null; then
    echo "Error: Cannot import ShadowByte modules"
    echo "Try: cd \$PROJECT && source \$VENV/bin/activate && python -m src"
    exit 1
fi

exec python -m src "\$@"
LAUNCHER

chmod +x /tmp/shadowbyte-launcher

# Try to install globally
if [[ -w /usr/local/bin ]]; then
    mv /tmp/shadowbyte-launcher /usr/local/bin/shadowbyte
    success "Installed to /usr/local/bin/shadowbyte"
else
    mkdir -p "$HOME/.local/bin"
    mv /tmp/shadowbyte-launcher "$HOME/.local/bin/shadowbyte"
    success "Installed to ~/.local/bin/shadowbyte"
    warn "Add ~/.local/bin to your PATH if not already there"
fi

# ================================================================
#  VERIFICATION
# ================================================================

step "Final verification"

cd "$PROJECT"
source "$VENV/bin/activate"

ERRORS=0

# Test Python imports
echo "Testing imports..."
python -c "import textual" 2>/dev/null && echo "✓ textual" || { echo "✗ textual"; ((ERRORS++)); }
python -c "import chromadb" 2>/dev/null && echo "✓ chromadb" || { echo "✗ chromadb"; ((ERRORS++)); }
python -c "import httpx" 2>/dev/null && echo "✓ httpx" || { echo "✗ httpx"; ((ERRORS++)); }
python -c "from src.memory.shadow_memory import ShadowMemory" 2>/dev/null && echo "✓ shadow_memory" || { echo "✗ shadow_memory"; ((ERRORS++)); }
python -c "from src.tools.executor import SecureExecutor" 2>/dev/null && echo "✓ executor" || { echo "✗ executor"; ((ERRORS++)); }
python -c "from src.llm.router import LocalLLMRouter" 2>/dev/null && echo "✓ router" || { echo "✗ router"; ((ERRORS++)); }
python -c "from src.ui.shadowbyte_tui import ShadowByte" 2>/dev/null && echo "✓ tui" || { echo "✗ tui"; ((ERRORS++)); }

# Test launcher
echo ""
echo "Testing launcher..."
if command -v shadowbyte &>/dev/null; then
    echo "✓ shadowbyte command available"
else
    echo "✗ shadowbyte command not found in PATH"
    ((ERRORS++))
fi

echo ""
echo "=========================================="
if [[ $ERRORS -eq 0 ]]; then
    echo -e "${GREEN}✓ Installation successful!${NC}"
    echo ""
    echo "To start ShadowByte, run:"
    echo "  shadowbyte"
    echo ""
    echo "Or manually:"
    echo "  cd $PROJECT"
    echo "  source $VENV/bin/activate"
    echo "  python -m src"
else
    echo -e "${YELLOW}! Installation completed with $ERRORS warnings${NC}"
    echo "You can still try to run it:"
    echo "  cd $PROJECT && source $VENV/bin/activate && python -m src"
fi
echo "=========================================="
echo "Log saved to: $LOG"
'''

# Save the fixed installer
with open('/tmp/install_fixed.sh', 'w') as f:
    f.write(fixed_installer)

print("✓ Fixed installer created at: /tmp/install_fixed.sh")
print("\nKey fixes in this version:")
print("1. Explicit python-pip installation check")
print("2. Robust venv creation with fallbacks")
print("3. Proper venv activation verification")
print("4. Fixed chromaDB version (<0.5.0 for compatibility)")
print("5. Simplified crawl_worker.py with better error handling")
print("6. Made crawl_worker.py executable (chmod +x)")
print("7. Better error messages and diagnostics")
print("8. System-site-packages fallback for venv")
print("9. Explicit pip upgrade in venv")
print("10. Comprehensive final verification")
print("\nTo use it:")
print("  cp /tmp/install_fixed.sh ~/Shadowbyte-Ai/install.sh")
print("  cd ~/Shadowbyte-Ai")
print("  chmod +x install.sh")
print("  ./install.sh")

