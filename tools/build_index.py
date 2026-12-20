#!/usr/bin/env python3
"""Builds index.json from plugins/<slug>/ and checks every plugin on the way.

  python3 tools/build_index.py          writes index.json
  python3 tools/build_index.py --check  only checks (exit 1 on a problem)

A plugin folder holds meta.json, the plugin file named in meta.json ("file": a .json, .js, .lua or .zip),
optionally screenshot.png, and for a .zip a _source/ folder with the text files of the zip. Folders starting with _ or . are skipped.
"""
import hashlib, json, os, re, sys, zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PLUGINS = os.path.join(ROOT, "plugins")
MAX_FILE = 2 * 1024 * 1024          # one .json, .js or .lua file, and every text file inside a zip
MAX_ZIP = 20 * 1024 * 1024          # a .zip plugin (models, textures and so on)
MAX_UNPACKED = 100 * 1024 * 1024    # a zip that is bigger than this once unpacked is refused (zip bomb)
MAX_ENTRIES = 2000
SRC_EXT = (".json", ".js", ".lua", ".glsl", ".frag", ".vert", ".txt")
SRC_DIR = "_source"                 # next to a zip: its text files, so the maintainer can read them in "Files changed"
MAX_SHOT = 1024 * 1024
CATEGORIES = {"weather", "effects", "games", "themes", "tools", "other"}
EXT = {".json", ".js", ".lua", ".zip"}
SLUG = re.compile(r"^[a-z0-9][a-z0-9-]{1,40}$")
# a private key or token inside a plugin is a hard stop
SECRETS = [r"ghp_[A-Za-z0-9]{20,}", r"github_pat_[A-Za-z0-9_]{20,}", r"sk-[A-Za-z0-9]{20,}", r"AIza[0-9A-Za-z_-]{30,}",
           r"AKIA[0-9A-Z]{16}", r"-----BEGIN [A-Z ]*PRIVATE KEY-----", r"xox[baprs]-[A-Za-z0-9-]{10,}"]
# these only set a flag the app shows next to the plugin
NET = [r"https?://", r"XMLHttpRequest", r"\bfetch\s*\(", r"WebSocket"]
CODE = [r"\beval\s*\(", r"new\s+Function\s*\(", r"loadstring\s*\(", r"os\.execute", r"io\.popen"]
# what people leave in the author field when they never filled it in (the app refuses the same words)
PLACEHOLDER_AUTHORS = {"me", "i", "author", "unknown", "anonymous", "your name", "name", "user", "none", "n/a", "\u044f", "\u0430\u0432\u0442\u043e\u0440"}
MIN_DESCRIPTION = 20

def zip_sources(path):
    """The text files of a plugin zip as {name: bytes}. Raises ValueError for a zip that is unsafe or too big."""
    out, total = {}, 0
    with zipfile.ZipFile(path) as z:
        infos = z.infolist()
        if len(infos) > MAX_ENTRIES:
            raise ValueError("zip has more than %d files" % MAX_ENTRIES)
        if sum(i.file_size for i in infos) > MAX_UNPACKED:
            raise ValueError("zip is over 100 MB when unpacked")
        if "plugin.json" not in [i.filename for i in infos]:
            raise ValueError("zip has no plugin.json at its top level")
        for i in infos:
            n = i.filename
            if i.is_dir():
                continue
            if n.startswith("/") or "\\" in n or n != os.path.normpath(n).replace(os.sep, "/") or ".." in n.split("/"):
                raise ValueError("zip has an unsafe file name: %r" % n)
            if n.lower().endswith(SRC_EXT):
                with z.open(i) as f:
                    data = f.read(MAX_FILE + 1)
                if len(data) > MAX_FILE:
                    raise ValueError("%s is over 2 MB" % n)
                total += len(data)
                if total > MAX_UNPACKED:
                    raise ValueError("the text files of the zip are over 100 MB")
                out[n] = data
    return out

def source_dir_files(d):
    """What is in plugins/<slug>/_source/ as {relative name: bytes}."""
    out = {}
    root = os.path.join(d, SRC_DIR)
    for base, _, files in os.walk(root):
        for f in files:
            p = os.path.join(base, f)
            out[os.path.relpath(p, root).replace(os.sep, "/")] = open(p, "rb").read()
    return out

def texts(path):
    """The text of the plugin file; for a zip, of every text file inside it."""
    if path.endswith(".zip"):
        return "\n".join(b.decode("utf-8", "replace") for b in zip_sources(path).values())
    with open(path, encoding="utf-8") as f:
        t = f.read()
    if path.endswith(".json"):
        json.loads(t)
    return t

def declared(path):
    """What a plugin file says about itself: its own top level for a .json, plugin.json for a .zip. None for .js and .lua (nothing to read)."""
    try:
        if path.endswith(".zip"):
            with zipfile.ZipFile(path) as z:
                data = json.loads(z.read("plugin.json").decode("utf-8"))
        elif path.endswith(".json"):
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
        else:
            return None
    except Exception:
        return None
    return data if isinstance(data, dict) else None

def check(slug):
    d = os.path.join(PLUGINS, slug)
    errs, flags = [], []
    mp = os.path.join(d, "meta.json")
    if not SLUG.match(slug):
        errs.append("folder name must be lower case letters, digits and - (2 to 41 characters)")
    if not os.path.isfile(mp):
        return None, ["meta.json is missing"]
    try:
        meta = json.load(open(mp, encoding="utf-8"))
    except Exception as e:
        return None, ["meta.json is not valid JSON: %s" % e]
    for k in ("name", "author", "github", "version", "category", "description", "file"):
        if not isinstance(meta.get(k), str) or not meta[k].strip():
            errs.append("meta.json needs \"%s\"" % k)
    if errs:
        return None, errs
    if not re.match(r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$", meta["github"].strip()):
        errs.append("\"github\" must be a GitHub user name (letters, digits and -)")
    if meta["category"] not in CATEGORIES:
        errs.append("category must be one of: " + ", ".join(sorted(CATEGORIES)))
    if len(meta["name"]) > 40 or len(meta["description"]) > 200:
        errs.append("name is at most 40 characters and description at most 200")
    if len(meta["description"].strip()) < MIN_DESCRIPTION:
        errs.append("description is at least %d characters: say what the plugin does" % MIN_DESCRIPTION)
    if len(meta["author"].strip()) < 2 or meta["author"].strip().lower() in PLACEHOLDER_AUTHORS:
        errs.append("author must be your real name or nickname, not a placeholder like \"%s\"" % meta["author"].strip()[:20])
    fp = os.path.join(d, meta["file"])
    if os.path.dirname(meta["file"]) or os.path.splitext(fp)[1].lower() not in EXT:
        errs.append("file must sit in the folder and end in " + ", ".join(sorted(EXT)))
    elif not os.path.isfile(fp):
        errs.append("file %s is missing" % meta["file"])
    if errs:
        return None, errs
    size = os.path.getsize(fp)
    is_zip = fp.lower().endswith(".zip")
    if size > (MAX_ZIP if is_zip else MAX_FILE):
        errs.append("plugin file is over %d MB" % ((MAX_ZIP if is_zip else MAX_FILE) // (1024 * 1024)))
    try:
        t = texts(fp)
    except Exception as e:
        return None, errs + ["plugin file is not valid: %s" % e]
    # the catalog line must describe the file it points to, or the app shows one plugin and installs another
    own = declared(fp)
    if own is not None:
        fname, fver = str(own.get("name", "")).strip(), str(own.get("version", "")).strip()
        if fname and fname[:40] != meta["name"].strip():
            errs.append("meta.json says name \"%s\" but the plugin file says \"%s\"" % (meta["name"].strip(), fname))
        if fver and fver != meta["version"].strip():
            errs.append("meta.json says version %s but the plugin file says %s" % (meta["version"].strip(), fver))
    if is_zip:
        # the text files of a zip must sit next to it in _source/, byte for byte, so a reader of the pull request sees what the zip holds
        if source_dir_files(d) != zip_sources(fp):
            errs.append("%s/ must hold exactly the text files of the zip (the bot makes it, do not edit it by hand)" % SRC_DIR)
    elif os.path.isdir(os.path.join(d, SRC_DIR)):
        errs.append("%s/ is only for zip plugins" % SRC_DIR)
    for p in SECRETS:
        if re.search(p, t):
            errs.append("looks like a private key or token is inside the plugin (%s)" % p[:12])
    network = any(re.search(p, t) for p in NET)
    code = any(re.search(p, t) for p in CODE)
    if code:
        flags.append("runs dynamic code (eval or similar): review by hand")
    shot = os.path.join(d, "screenshot.png")
    has_shot = os.path.isfile(shot)
    if has_shot and os.path.getsize(shot) > MAX_SHOT:
        errs.append("screenshot.png is over 1 MB")
    if errs:
        return None, errs
    entry = {
        "id": slug, "name": meta["name"].strip(), "author": meta["author"].strip(), "github": meta["github"].strip(), "version": meta["version"].strip(),
        "category": meta["category"], "description": meta["description"].strip(),
        "file": "plugins/%s/%s" % (slug, meta["file"]), "size": size,
        "sha256": hashlib.sha256(open(fp, "rb").read()).hexdigest(),
        "network": network, "review": code,
    }
    if has_shot:
        entry["screenshot"] = "plugins/%s/screenshot.png" % slug
    if isinstance(meta.get("min_app"), str):
        entry["min_app"] = meta["min_app"]
    return entry, flags

def main():
    only_check = "--check" in sys.argv
    entries, bad = [], 0
    for slug in sorted(os.listdir(PLUGINS)) if os.path.isdir(PLUGINS) else []:
        if slug.startswith(("_", ".")) or not os.path.isdir(os.path.join(PLUGINS, slug)):
            continue
        entry, notes = check(slug)
        if entry is None:
            bad += 1
            for n in notes:
                print("ERROR %s: %s" % (slug, n))
            continue
        for n in notes:
            print("NOTE  %s: %s" % (slug, n))
        entries.append(entry)
        print("ok    %s v%s (%d KB%s)" % (slug, entry["version"], entry["size"] // 1024, ", network" if entry["network"] else ""))
    if bad:
        print("%d plugin(s) failed" % bad)
        sys.exit(1)
    if only_check:
        return
    index = {"v": 1, "count": len(entries), "plugins": entries}
    with open(os.path.join(ROOT, "index.json"), "w", encoding="utf-8") as f:
        json.dump(index, f, indent=1, ensure_ascii=False)
        f.write("\n")
    print("index.json written: %d plugin(s)" % len(entries))

if __name__ == "__main__":
    main()
