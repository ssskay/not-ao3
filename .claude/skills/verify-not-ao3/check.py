#!/usr/bin/env python3
"""Opens not-ao3 the way a reader does, clicks through it, and keeps screenshots as proof.

  python3 check.py                 every feature
  python3 check.py --only post     one feature (browse, read, kudos, post, copy, phone)
  python3 check.py --doctor        only start the app and check it is worth driving

Runs on a throwaway data folder (NOTAO3_HOME) and a free port: the real shelf is never read or changed.
Proof goes to audits/<stamp>-app-check/ (index.html, REPORT.md, app.log, *.png). Exit code 0 = all passed.
"""
import argparse
import datetime as dt
import functools
import html
import http.server
import logging
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[3]
log = logging.getLogger("app-check")
ALICE, MOBY = "Alice's Adventures in Wonderland", "Moby-Dick"


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class App:
    """One private copy of the app. stop() ends only the process this started."""
    def __init__(self, logfile):
        self.home = Path(tempfile.mkdtemp(prefix="not-ao3-check-"))
        self.port = free_port()
        self.url = f"http://127.0.0.1:{self.port}/"
        self.logfile = open(logfile, "a", encoding="utf-8")
        env = {**os.environ, "NOTAO3_HOME": str(self.home)}
        env.pop("NOTAO3_APP", None)
        self.proc = subprocess.Popen([sys.executable, str(ROOT / "notao3.py"), "serve", "--no-open", "--port", str(self.port)],
                                     env=env, stdout=self.logfile, stderr=subprocess.STDOUT)

    def doctor(self, timeout=180):
        end = time.time() + timeout
        while time.time() < end:
            if self.proc.poll() is not None:
                raise RuntimeError(f"the app stopped while starting (exit {self.proc.returncode}); see app.log")
            try:
                ping = urllib.request.urlopen(self.url + "api/ping", timeout=2).read().decode()
                if str(self.home.resolve()) not in ping:
                    raise RuntimeError(f"port {self.port} belongs to another copy: {ping}")
                return ping
            except OSError:
                time.sleep(0.5)
        raise RuntimeError("the app did not start in time; see app.log")

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        self.logfile.close()
        shutil.rmtree(self.home, ignore_errors=True)


class Check:
    def __init__(self, app, browser, out):
        self.app, self.browser, self.out = app, browser, out
        self.rows, self.n, self.feature, self.last = [], 0, "", None

    def page(self, width=1200, height=850):
        ctx = self.browser.new_context(viewport={"width": width, "height": height}, accept_downloads=True)
        ctx.set_default_timeout(15000)
        p = self.last = ctx.new_page()
        p.on("pageerror", lambda ex: self.row(False, "no script errors on the page", f"{p.url}: {ex}"))
        return p

    def row(self, ok, what, saw="", shot=""):
        self.rows.append((self.feature, bool(ok), what, str(saw), shot))
        log.info("%s %s: %s%s", "PASS" if ok else "FAIL", self.feature, what, f" ({saw})" if saw != "" else "")

    def see(self, p, ok, what, saw="", at=None):
        """Record a result with a screenshot of what was on screen."""
        self.n += 1
        name = f"{self.n:02d}-{self.feature}-{re.sub(r'[^a-z0-9]+', '-', what.lower())[:45].strip('-')}.png"
        if at is not None:
            at.scroll_into_view_if_needed()
        p.screenshot(path=str(self.out / name))
        self.row(ok, what, saw, name)


def shown(p):
    return p.locator("ol.work.index > li.blurb:visible")


def open_work(p, base, title):
    p.goto(base + "works/index.html")
    p.locator("li.blurb h4 a", has_text=title).first.click()
    p.wait_for_selector(".work[data-work]")


def browse(c):
    p = c.page()
    p.goto(c.app.url)
    n = p.locator("ol.work.index > li.blurb").count()
    c.see(p, n > 0, "home page lists works", f"{n} works")
    credit = p.locator("#footer a[href='https://sarakay.me']")
    if credit.count():
        c.see(p, credit.inner_text() == "Sara Kay", "the footer credits Sara Kay with a link to sarakay.me", at=credit)
    else:
        c.see(p, False, "the footer credits Sara Kay with a link to sarakay.me", "link missing", at=p.locator("#footer"))
    p.fill("#site_search", "whale")
    p.click("#search input[type=submit]")
    p.wait_for_selector("#nao-q")
    titles = shown(p).locator("h4 > a:first-child").all_inner_texts()
    c.see(p, any(MOBY in t for t in titles) and p.input_value("#nao-q") == "whale", "header search finds Moby-Dick from 'whale'", titles)
    p.fill("#nao-q", "zzzz-nothing")
    c.see(p, shown(p).count() == 0 and "Showing 0 of" in p.inner_text(".nao-count"), "a search with no matches says so", p.inner_text(".nao-count"))
    p.fill("#nao-q", "")
    total = shown(p).count()
    p.select_option("#nao-sort", "title")
    got = shown(p).evaluate_all("els => els.map(x => x.dataset.title)")
    c.see(p, got == p.evaluate("a => [...a].sort((x, y) => x.localeCompare(y))", got) and len(got) == total, "sort by title is alphabetical", got[:3])
    p.select_option("#nao-sort", "words")
    words = [int(w) for w in shown(p).evaluate_all("els => els.map(x => x.dataset.words)")]
    c.see(p, words == sorted(words, reverse=True), "sort by word count puts the longest first", words[:3])
    fandom = p.locator("#nao-fandom option").nth(1).inner_text()
    p.select_option("#nao-fandom", fandom)
    ok = 0 < shown(p).count() < total and all(fandom in f.split("|") for f in shown(p).evaluate_all("els => els.map(x => x.dataset.fandoms)"))
    c.see(p, ok, "the fandom menu narrows the list", f"{fandom}: {p.inner_text('.nao-count')}")
    p.click("nav >> text=Fandoms")
    link = p.locator("#main ul.tags a").first
    name = link.inner_text()
    link.click()
    p.wait_for_selector("#main ol.work.index")
    c.see(p, shown(p).count() > 0 and name in p.inner_text("#main h2"), "a fandom page opens and lists its works", p.inner_text("#main h2"))
    p.context.close()


def read(c):
    p = c.page()
    open_work(p, c.app.url, ALICE)
    c.see(p, "Down the Rabbit-Hole" in p.inner_text("#chapters"), "a work opens on chapter 1")
    p.locator("li.chapter.next a").click()
    p.wait_for_url("**/chapters/2.html*")
    c.see(p, "Pool of Tears" in p.inner_text("#chapters"), "Next Chapter goes to chapter 2", p.inner_text("#chapters h3.title"))
    p.locator("li.chapter.previous a").click()
    p.wait_for_url("**/index.html*")
    c.row("Down the Rabbit-Hole" in p.inner_text("#chapters"), "Previous Chapter goes back to chapter 1")
    p.locator("select.nao-jump").select_option(index=6)
    p.wait_for_url("**/chapters/7.html*")
    c.see(p, "Mad Tea-Party" in p.inner_text("#chapters h3.title"), "the chapter menu jumps to chapter 7", p.inner_text("#chapters h3.title"))
    p.click("text=Entire Work")
    p.wait_for_url("**/full.html*")
    n = p.locator("#chapters h3.title").count()
    c.see(p, n == 12, "Entire Work shows all 12 chapters", n)
    for label in ("Download HTML", "Download Text"):
        with p.expect_download() as d:
            p.click(f"text={label}")
        f = Path(d.value.path())
        c.row("Rabbit-Hole" in f.read_text(encoding="utf-8", errors="replace") or "RABBIT-HOLE" in f.read_text(encoding="utf-8", errors="replace").upper(),
              f"{label} gives a file with the book in it", f"{d.value.suggested_filename}, {f.stat().st_size:,} bytes")
    p.context.close()


def kudos(c):
    p = c.page()
    open_work(p, c.app.url, ALICE)
    before = p.inner_text("dd.nao-kudos-count")
    p.locator("ul.work.navigation .nao-kudos-btn").click()
    msg = p.locator(".nao-kudos-msg")
    c.see(p, before == "0" and p.inner_text("dd.nao-kudos-count") == "1" and msg.is_visible(), "Kudos counts once and says thanks", msg.inner_text(), at=msg)
    p.locator("#feedback .nao-kudos-btn").click()
    c.see(p, p.inner_text("dd.nao-kudos-count") == "1" and "already" in msg.inner_text(), "a second Kudos is not counted", msg.inner_text(), at=msg)
    later = p.locator(".nao-later-btn")
    later.click()
    c.see(p, later.inner_text() == "Mark as Read", "Mark for Later changes to Mark as Read", later.inner_text(), at=later)
    p.click("nav >> text=Marked for Later")
    p.wait_for_selector("#nao-later", state="attached")
    a, b = p.locator("#nao-later li.blurb").count(), p.locator("#nao-kudos li.blurb").count()
    c.see(p, a == 1 and b == 1, "Marked for Later page lists the work in both lists", f"later {a}, kudos {b}")
    p.reload()
    c.row(p.locator("#nao-later li.blurb").count() == 1, "it is still there after a reload")
    p.locator("#nao-later h4 a").first.click()
    p.locator(".nao-later-btn").click()
    p.click("nav >> text=Marked for Later")
    c.see(p, p.locator("#nao-later li.blurb").count() == 0 and p.locator("#nao-later-empty").is_visible(), "Mark as Read takes it off the list")
    p.context.close()


def post(c):
    p = c.page()
    p.goto(c.app.url)
    p.click("nav >> text=Post")
    p.wait_for_selector("#nao-post", state="visible")
    p.click("#nao-post input[type=submit]")
    c.see(p, "Add a file or a link" in p.inner_text("#nao-post-status"), "posting nothing asks for a file or link", p.inner_text("#nao-post-status"), at=p.locator("#nao-post-status"))
    p.set_input_files("#nao-files", {"name": "bad.exe", "mimeType": "application/octet-stream", "buffer": b"MZ"})
    p.click("#nao-post input[type=submit]")
    p.wait_for_function("document.getElementById('nao-post-status').textContent.startsWith(\"Couldn't\")")
    c.see(p, "can't read .exe" in p.inner_text("#nao-post-status"), "a file it can't read is turned away", p.inner_text("#nao-post-status"), at=p.locator("#nao-post-status"))
    # a page that tries to run a script, posted with awkward characters in every box
    evil = ("<html><head><title>x</title></head><body><article><h1>A Test Page</h1><p>Hello from the checker. "
            + "Plain words for the body. " * 30 + "</p><img src=x onerror=\"window.PWNED=1\"><script>window.PWNED=1</script></article></body></html>")
    p.set_input_files("#nao-files", {"name": "test page.html", "mimeType": "text/html", "buffer": evil.encode()})
    title = 'Checker\'s "Test" <b>Work</b> & ちいかわ'
    p.fill("#nao-title", title)
    p.fill("#nao-fandom-in", "Checker Fandom")
    p.fill("#nao-author", "App Checker")
    p.fill("#nao-tags", "Made By A Checker")
    p.select_option("#nao-rating", "Teen And Up Audiences")
    c.see(p, True, "the Post form filled in")
    p.click("#nao-post input[type=submit]")
    p.wait_for_selector(".work[data-work]", timeout=120000)
    got = p.inner_text("h2.title")
    meta = p.inner_text("dl.work.meta")
    c.see(p, got.strip() == title, "the new work opens with the exact title typed", got)
    c.row(all(t in meta for t in ("Checker Fandom", "Teen And Up", "Made By A Checker")) and "App Checker" in p.inner_text("h3.byline"), "fandom, rating, tag and creator were kept")
    c.row(p.evaluate("window.PWNED === undefined") and "Hello from the checker" in p.inner_text("#chapters"), "the text came through and the page's script did not run")
    saved = [f.relative_to(c.app.home).as_posix() for f in (c.app.home / "shelf").rglob("*.html") if ".clean" not in f.parts]
    c.row(len(saved) == 1 and saved[0].startswith("shelf/Checker Fandom/"), "the file was saved in its fandom folder", saved)
    p.goto(c.app.url + "works/index.html")
    c.see(p, title in shown(p).first.inner_text(), "the new work is on the Browse page", f"{shown(p).count()} work(s); your own shelf replaces the demo")
    p.context.close()


def copy(c):
    """The online demo: same pages on a plain host, where posting can't work."""
    handler = functools.partial(type("Quiet", (http.server.SimpleHTTPRequestHandler,), {"log_message": lambda *a: None}), directory=str(c.app.home / "site"))
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        p = c.page()
        p.goto(f"http://127.0.0.1:{srv.server_address[1]}/works/new.html")
        p.wait_for_selector("#nao-post-offline", state="visible")
        c.see(p, not p.locator("#nao-post").is_visible(), "the online copy hides the Post form and explains why")
        p.context.close()
    finally:
        srv.shutdown()


def phone(c):
    p = c.page(390, 844)
    for name, path in (("home", ""), ("browse", "works/index.html"), ("post", "works/new.html"), ("marked for later", "me.html")):
        p.goto(c.app.url + path)
        over = p.evaluate("document.documentElement.scrollWidth - window.innerWidth")
        c.see(p, over <= 1, f"{name} page fits a phone screen", f"{over}px too wide" if over > 1 else "fits")
    p.goto(c.app.url + "works/index.html")
    gap = p.evaluate("""() => { const b = document.querySelector('.nao-filters fieldset').getBoundingClientRect();
        return Math.round(Math.min(...[...document.querySelectorAll('.nao-filters input, .nao-filters select')].map(x => b.right - x.getBoundingClientRect().right))) }""")
    c.see(p, gap >= 8, "the filter menus stay inside their box on a phone", f"{gap}px from the box edge")
    open_work(p, c.app.url, ALICE)
    over = p.evaluate("document.documentElement.scrollWidth - window.innerWidth")
    c.see(p, over <= 1, "work page fits a phone screen", f"{over}px too wide" if over > 1 else "fits")
    p.context.close()


# post goes last: the first posted file replaces the demo shelf the others rely on
FEATURES = {f.__name__: f for f in (browse, read, kudos, copy, phone, post)}


def write_report(c, out, stamp):
    ok = sum(r[1] for r in c.rows)
    head = f"{ok} of {len(c.rows)} checks passed"
    (out / "REPORT.md").write_text(f"# not-ao3 app check {stamp}\n\n{head}. App file: {ROOT / 'notao3.py'}\n\n" + "\n".join(
        f"- {'PASS' if r[1] else 'FAIL'} [{r[0]}] {r[2]}" + (f": {r[3]}" if r[3] else "") + (f" ({r[4]})" if r[4] else "") for r in c.rows) + "\n", encoding="utf-8")
    cards = "".join(
        f"<figure class={'ok' if r[1] else 'bad'}><figcaption><b>{'Passed' if r[1] else 'FAILED'}</b> {html.escape(r[2])}"
        f"<small>{html.escape(r[3])}</small></figcaption>" + (f"<a href='{r[4]}'><img src='{r[4]}' loading=lazy></a>" if r[4] else "") + "</figure>"
        for r in sorted(c.rows, key=lambda r: r[1]))
    (out / "index.html").write_text(
        "<!doctype html><meta charset=utf-8><title>not-ao3 app check</title><style>body{font:20px/1.45 system-ui;width:80%;margin:2em auto;color:#222;background:#fff}"
        "main{display:grid;grid-template-columns:repeat(auto-fill,minmax(420px,1fr));gap:24px;align-items:start}figure{margin:0;border:2px solid #bbb;border-radius:8px;padding:14px}"
        ".bad{border-color:#900}.bad b{color:#900}.ok b{color:#176b2c}small{display:block;color:#555;overflow-wrap:anywhere}img{width:100%;margin-top:10px;border:1px solid #ddd}</style>"
        f"<h1>not-ao3 app check</h1><p>{stamp}. {head}.</p><main>{cards}</main>", encoding="utf-8")
    return ok == len(c.rows)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--only", choices=FEATURES)
    ap.add_argument("--doctor", action="store_true")
    args = ap.parse_args()
    stamp = dt.datetime.now().strftime("%Y-%m-%d-%H%M%S")
    out = ROOT / "audits" / f"{stamp}-app-check"
    out.mkdir(parents=True)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    app = App(out / "app.log")
    try:
        log.info("app ready: %s", app.doctor())
        if args.doctor:
            return 0
        with sync_playwright() as pw:
            try:
                browser = pw.chromium.launch()
            except Exception:
                log.info("no Playwright browser here, using installed Chrome (hidden, separate profile)")
                browser = pw.chromium.launch(channel="chrome")
            c = Check(app, browser, out)
            for name in ([args.only] if args.only else FEATURES):
                c.feature = name
                try:
                    FEATURES[name](c)
                except Exception as ex:
                    log.exception("%s stopped early", name)
                    after = next((r[2] for r in reversed(c.rows) if r[0] == name), "the start")
                    saw = f"the next step after '{after}' did not happen: {str(ex).splitlines()[0]}"
                    try:
                        c.see(c.last, False, "got stuck", saw)
                    except Exception:
                        c.row(False, "got stuck", saw)
            browser.close()
        good = write_report(c, out, stamp)
        log.info("proof: %s", out / "index.html")
        return 0 if good else 1
    finally:
        app.stop()


if __name__ == "__main__":
    sys.exit(main())
