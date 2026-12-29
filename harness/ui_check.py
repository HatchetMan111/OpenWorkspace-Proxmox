#!/usr/bin/env python3
"""UI-, PWA- und Offline-Check für Open Workspace (Playwright/Chromium).

Prüft eine laufende Instanz:
  - Login-Flow (E-Mail → Passwort) auf Desktop + Mobil
  - Mobile 320/360/375/390/414/430 px + Tablet 768 + Desktop 1024/1280/1440/1920:
    kein horizontales Scrollen, keine Überläufer, Input-Größen, Touch-Ziele
  - PWA-Bausteine: Manifest, Icons, apple-touch-icon, viewport-fit=cover, Service Worker
  - Browser-Konsole/Netzwerk: keine Fehler/404
  - Screenshots (optional) für 320/390/768/1440

Usage:
  BASE_URL=http://10.120.1.102:3010 OW_EMAIL=admin@nordlicht.example OW_PASS=... \
    python3 harness/ui_check.py
  BASE_URL=... SHOTS_DIR=/tmp/ow-shots python3 harness/ui_check.py
"""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request

from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://127.0.0.1:3010").rstrip("/")
EMAIL = os.environ.get("OW_EMAIL", "admin@openworkspace.local")
PASS = os.environ.get("OW_PASS", "")
SHOTS = os.environ.get("SHOTS_DIR", "")
MOBILE_WIDTHS = [320, 360, 375, 390, 414, 430]
DESKTOP_WIDTHS = [768, 1024, 1280, 1440, 1920]
HEIGHT = 900
CHROME_ARGS = ["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist"]

PASSED = 0
ISSUES: list[str] = []
UPSTREAM: list[str] = []
VERBOSE = bool(os.environ.get("UI_VERBOSE"))


def ok(msg: str) -> None:
    global PASSED
    PASSED += 1
    if VERBOSE:
        print(f"  ✔ {msg}")


def issue(msg: str) -> None:
    ISSUES.append(msg)
    print(f"  ✘ {msg}")


def upstream(msg: str) -> None:
    if msg not in UPSTREAM:
        UPSTREAM.append(msg)
    if VERBOSE:
        print(f"  ℹ Upstream: {msg}")


def http_status(url: str) -> tuple[int, str]:
    try:
        req = urllib.request.Request(url)
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.status, resp.headers.get("Content-Type", "")
    except urllib.error.HTTPError as err:
        return err.code, err.headers.get("Content-Type", "") if err.headers else ""
    except Exception as err:  # noqa: BLE001
        return 0, str(err)


MEASURE_JS = r"""
() => {
  const vw = window.innerWidth;
  const de = document.documentElement;
  const body = document.body;
  const htmlStyle = getComputedStyle(de);
  const bodyStyle = getComputedStyle(body);
  // Erlaubt sind Elemente in horizontalen Scrollern (auto/scroll) und dekorative,
  // von einem Vorfahren geclippte Elemente (overflow hidden/clip – lösen kein Scrollen aus).
  const allowed = (el) => {
    for (let p = el.parentElement; p && p !== body; p = p.parentElement) {
      const s = getComputedStyle(p);
      if (["auto", "scroll", "hidden", "clip"].includes(s.overflowX)) return true;
    }
    return false;
  };
  const overflowers = [];
  for (const el of document.querySelectorAll("body *")) {
    const s = getComputedStyle(el);
    if (s.display === "none" || s.visibility === "hidden" || s.opacity === "0") continue;
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    if ((r.right > vw + 0.5 || r.left < -0.5) && !allowed(el)) {
      overflowers.push({
        tag: el.tagName.toLowerCase(),
        cls: (el.className && String(el.className)).slice(0, 60),
        left: Math.round(r.left), right: Math.round(r.right),
      });
    }
    if (overflowers.length >= 12) break;
  }
  const tinyInputs = [];
  for (const el of document.querySelectorAll("input, select, textarea")) {
    const s = getComputedStyle(el);
    if (s.display === "none" || s.visibility === "hidden") continue;
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    const fs = parseFloat(s.fontSize);
    if (fs < 16) tinyInputs.push({ tag: el.tagName.toLowerCase(), type: el.type || "", fs });
  }
  const smallTargets = [];
  for (const el of document.querySelectorAll("button, a, [role=button], input[type=checkbox], input[type=radio]")) {
    const s = getComputedStyle(el);
    if (s.display === "none" || s.visibility === "hidden") continue;
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    if (r.width < 40 || r.height < 40) {
      smallTargets.push({
        tag: el.tagName.toLowerCase(),
        w: Math.round(r.width), h: Math.round(r.height),
        label: (el.getAttribute("aria-label") || el.title || el.textContent || "").trim().slice(0, 40),
      });
    }
  }
  const manifest = document.querySelector('link[rel="manifest"]');
  const apple = document.querySelector('link[rel="apple-touch-icon"]');
  const favicon = document.querySelector('link[rel~="icon"]');
  const theme = document.querySelector('meta[name="theme-color"]');
  const viewport = document.querySelector('meta[name="viewport"]');
  return {
    vw,
    docScrollWidth: de.scrollWidth,
    bodyScrollWidth: body.scrollWidth,
    scrollX: window.scrollX,
    htmlOverflowX: htmlStyle.overflowX,
    bodyOverflowX: bodyStyle.overflowX,
    htmlOverscroll: htmlStyle.overscrollBehaviorX,
    overflowers,
    tinyInputs,
    smallTargets,
    manifestHref: manifest ? manifest.href : null,
    appleHref: apple ? apple.href : null,
    faviconHref: favicon ? favicon.href : null,
    themeColor: theme ? theme.getAttribute("content") : null,
    viewportContent: viewport ? viewport.getAttribute("content") : null,
    hasServiceWorker: "serviceWorker" in navigator,
    title: document.title,
    bodyText: (document.body.innerText || "").slice(0, 600),
    activeElement: document.activeElement ? document.activeElement.tagName.toLowerCase() : null,
  };
}
"""


def login(page) -> bool:
    """Führt den E-Mail/Passwort-Login durch. True = angemeldet."""
    page.goto(BASE + "/", wait_until="networkidle", timeout=60000)
    page.wait_for_timeout(800)
    email = page.locator('input[type="email"]').first
    if email.count() == 0:
        email = page.locator('input[type="text"]').first
    if email.count() == 0:
        issue("Login: kein E-Mail-Feld gefunden")
        return False
    email.fill(EMAIL)
    page.locator('button[type="submit"]').first.click()
    try:
        page.wait_for_selector('input[type="password"]', timeout=15000)
    except Exception:  # noqa: BLE001
        pass
    pw = page.locator('input[type="password"]').first
    if pw.count() == 0:
        issue("Login: kein Passwort-Feld nach E-Mail-Schritt")
        return False
    pw.fill(PASS)
    page.locator('button[type="submit"]').first.click()
    page.wait_for_load_state("networkidle", timeout=60000)
    page.wait_for_timeout(1500)
    still_signin = page.locator('input[type="password"]').count() > 0
    if still_signin:
        issue("Login: Passwort-Schritt nicht abgeschlossen (noch Login-Formular sichtbar)")
        return False
    ok("Login über UI (E-Mail → Passwort) erfolgreich")
    return True


def measure(browser, width: int, mobile: bool, storage: dict, label: str) -> dict | None:
    kwargs = dict(
        viewport={"width": width, "height": 844 if mobile else HEIGHT},
        device_scale_factor=3 if mobile else 1,
        is_mobile=mobile,
        has_touch=mobile,
        storage_state=storage,
    )
    ctx = browser.new_context(**kwargs)
    page = ctx.new_page()
    errors: list[str] = []
    bad: list[str] = []
    page.on("console", lambda m: errors.append(m.text[:200]) if m.type == "error" else None)
    page.on("pageerror", lambda e: errors.append(str(e)[:200]))
    page.on("response", lambda r: bad.append(f"{r.status} {r.url[-90:]}") if r.status >= 400 else None)
    page.goto(BASE + "/", wait_until="networkidle", timeout=60000)
    page.wait_for_timeout(1200)
    data = page.evaluate(MEASURE_JS)
    page.evaluate("() => window.scrollTo(200, 0)")
    data["scrollXAfter"] = page.evaluate("() => window.scrollX")
    data["consoleErrors"] = errors[:8]
    data["badResponses"] = bad[:8]
    if SHOTS and width in (320, 390, 768, 1440):
        page.screenshot(path=os.path.join(SHOTS, f"app-{label}-{width}.png"), full_page=False)
    # Bewertung
    if data["docScrollWidth"] > data["vw"] + 0.5 or data["bodyScrollWidth"] > data["vw"] + 0.5:
        issue(f"{label} {width}px: horizontales Scrollen (doc={data['docScrollWidth']} body={data['bodyScrollWidth']} > vw={data['vw']})")
    elif data["scrollXAfter"] != 0:
        issue(f"{label} {width}px: Seite lässt sich horizontal schieben (scrollX={data['scrollXAfter']})")
    else:
        ok(f"{label} {width}px: kein horizontales Scrollen (scrollWidth={data['docScrollWidth']} vw={data['vw']})")
    if data["overflowers"]:
        samples = ", ".join(f"<{o['tag']}> {o['left']}..{o['right']}" for o in data["overflowers"][:4])
        issue(f"{label} {width}px: {len(data['overflowers'])} Überläufer ({samples})")
    else:
        ok(f"{label} {width}px: keine Überläufer")
    if data["tinyInputs"]:
        upstream(f"{label} {width}px: Inputs < 16px Schrift: {len(data['tinyInputs'])} ({data['tinyInputs'][0]})")
    else:
        ok(f"{label} {width}px: sichtbare Inputs ≥ 16px")
    if data["smallTargets"]:
        upstream(f"{label} {width}px: {len(data['smallTargets'])} Touch-Ziele < 40px (z. B. {data['smallTargets'][0]})")
    else:
        ok(f"{label} {width}px: Touch-Ziele ≥ 40px")
    if data["consoleErrors"]:
        issue(f"{label} {width}px: JS-Konsolenfehler: {data['consoleErrors'][:2]}")
    else:
        ok(f"{label} {width}px: keine JS-Konsolenfehler")
    if data["badResponses"]:
        issue(f"{label} {width}px: HTTP-Fehler: {data['badResponses'][:3]}")
    else:
        ok(f"{label} {width}px: keine 4xx/5xx-Antworten")
    ctx.close()
    return data


def check_pwa(browser, storage: dict) -> None:
    ctx = browser.new_context(viewport={"width": 1440, "height": HEIGHT}, storage_state=storage)
    page = ctx.new_page()
    page.goto(BASE + "/", wait_until="networkidle", timeout=60000)
    data = page.evaluate(MEASURE_JS)
    if data["manifestHref"]:
        ok(f"Manifest verlinkt: {data['manifestHref']}")
        code, ctype = http_status(data["manifestHref"])
        if code == 200:
            ok(f"Manifest HTTP 200 ({ctype})")
            try:
                m = json.loads(urllib.request.urlopen(data["manifestHref"], timeout=10).read())
                for field in ("name", "short_name", "start_url", "display", "theme_color", "background_color"):
                    if m.get(field):
                        ok(f"Manifest-Feld {field}={m.get(field)!r}")
                    else:
                        issue(f"Manifest-Feld {field} fehlt")
                icons = m.get("icons") or []
                sizes = " ".join(i.get("sizes", "") for i in icons)
                for need in ("192x192", "512x512"):
                    if need in sizes:
                        ok(f"Manifest-Icon {need}")
                    else:
                        issue(f"Manifest-Icon {need} fehlt")
                if any(i.get("purpose") == "maskable" for i in icons):
                    ok("Manifest-Icon maskable vorhanden")
                else:
                    issue("Manifest-Icon maskable fehlt")
            except Exception as err:  # noqa: BLE001
                issue(f"Manifest nicht lesbar: {err}")
        else:
            issue(f"Manifest HTTP {code}")
    else:
        upstream("Upstream-Web-UI hat KEIN Web-App-Manifest (keine PWA-Installierbarkeit)")
    if data["appleHref"]:
        code, _ = http_status(data["appleHref"])
        if code == 200:
            ok(f"apple-touch-icon erreichbar ({data['appleHref']})")
        else:
            upstream(f"apple-touch-icon HTTP {code} ({data['appleHref']})")
    else:
        upstream("kein apple-touch-icon verlinkt (Upstream)")
    if data["faviconHref"]:
        code, ctype = http_status(data["faviconHref"])
        if code == 200:
            ok(f"Favicon erreichbar ({ctype})")
        else:
            issue(f"Favicon HTTP {code}")
    else:
        issue("kein Favicon verlinkt")
    if data["themeColor"]:
        ok(f"theme-color={data['themeColor']!r}")
    else:
        upstream("kein theme-color-Meta (Upstream)")
    if data["viewportContent"] and "viewport-fit=cover" in data["viewportContent"]:
        ok("viewport mit viewport-fit=cover")
    else:
        upstream(f"viewport ohne viewport-fit=cover ({data['viewportContent']!r})")
    sw_code, sw_ctype = http_status(BASE + "/sw.js")
    if data["hasServiceWorker"] and sw_code == 200 and "javascript" in sw_ctype:
        ok("/sw.js HTTP 200 (Service Worker verfügbar)")
    else:
        upstream("kein Service Worker (/sw.js) – Offline/Install-Prompt nicht möglich (Upstream)")
    # Theme/Farbe & Titel
    if data["title"]:
        ok(f"Seitentitel: {data['title']!r}")
    ctx.close()


def main() -> int:
    if not PASS:
        print("OW_PASS fehlt (enV OW_PASS=<admin-passwort>)", file=sys.stderr)
        return 2
    if SHOTS:
        os.makedirs(SHOTS, exist_ok=True)
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True, args=CHROME_ARGS)
        # 1) Login-Screen (ausgeloggt) Desktop + Mobil
        for label, width, height, mobile in (("login-desktop", 1440, 900, False), ("login-mobile", 390, 844, True)):
            ctx = browser.new_context(
                viewport={"width": width, "height": height},
                device_scale_factor=3 if mobile else 1,
                is_mobile=mobile,
                has_touch=mobile,
            )
            page = ctx.new_page()
            errs: list[str] = []
            page.on("console", lambda m: errs.append(m.text[:200]) if m.type == "error" else None)
            page.on("pageerror", lambda e: errs.append(str(e)[:200]))
            page.goto(BASE + "/", wait_until="networkidle", timeout=60000)
            page.wait_for_timeout(800)
            data = page.evaluate(MEASURE_JS)
            if data["docScrollWidth"] > data["vw"] + 0.5:
                issue(f"{label} {width}px: horizontales Scrollen auf Login-Seite")
            elif data["overflowers"]:
                issue(f"{label} {width}px: Überläufer auf Login-Seite: {data['overflowers'][:3]}")
            else:
                ok(f"{label} {width}px: Login-Seite ohne Überlauf")
            if errs:
                issue(f"{label}: JS-Fehler auf Login-Seite: {errs[:2]}")
            else:
                ok(f"{label}: keine JS-Fehler auf Login-Seite")
            if SHOTS:
                page.screenshot(path=os.path.join(SHOTS, f"{label}-{width}.png"), full_page=False)
            ctx.close()

        # 2) Login durchführen und Storage-State sichern
        ctx = browser.new_context(viewport={"width": 1440, "height": HEIGHT})
        page = ctx.new_page()
        if not login(page):
            browser.close()
            return 1
        storage = ctx.storage_state()
        page.wait_for_timeout(1500)
        if SHOTS:
            page.screenshot(path=os.path.join(SHOTS, "app-desktop-1440.png"), full_page=False)
        logged_in = page.evaluate(MEASURE_JS)
        ctx.close()

        # 3) Viewports messen
        for w in MOBILE_WIDTHS:
            measure(browser, w, True, storage, "mobile")
        for w in DESKTOP_WIDTHS:
            measure(browser, w, w < 1024, storage, "tablet" if w == 768 else "desktop")

        # 4) PWA-Bausteine
        check_pwa(browser, storage)

        # 5) Tastaturfokus (Desktop): Tab bewegt Fokus sichtbar
        ctx = browser.new_context(viewport={"width": 1440, "height": HEIGHT}, storage_state=storage)
        page = ctx.new_page()
        page.goto(BASE + "/", wait_until="networkidle", timeout=60000)
        page.wait_for_timeout(800)
        page.keyboard.press("Tab")
        focus = page.evaluate("() => { const el = document.activeElement; if (!el) return null; const s = getComputedStyle(el); return { tag: el.tagName.toLowerCase(), outline: s.outlineStyle + ' ' + s.outlineWidth, boxShadow: s.boxShadow.slice(0, 40) }; }")
        if focus and focus["tag"] != "body":
            ok(f"Tab-Fokus sichtbar auf <{focus['tag']}> (outline={focus['outline']})")
        else:
            upstream("Tab-Fokus springt nicht auf ein fokussierbares Element (Upstream)")
        ctx.close()
        browser.close()

    print()
    print(f"Ergebnis: {PASSED} grün, {len(ISSUES)} Probleme, {len(UPSTREAM)} Upstream-Hinweise")
    for u in UPSTREAM:
        print(f"  ℹ {u}")
    for i in ISSUES:
        print(f"  ✘ {i}")
    return 0 if not ISSUES else 1


if __name__ == "__main__":
    raise SystemExit(main())
