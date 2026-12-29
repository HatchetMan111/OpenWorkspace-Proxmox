#!/usr/bin/env python3
"""Nimmt docs/preview.png (1440x900) und docs/preview-mobile.png (390x844) der Live-UI auf.

Usage: BASE_URL=http://<ct-ip>:3010 OW_EMAIL=... OW_PASS=... python3 harness/capture_preview.py
"""
from __future__ import annotations

import os
from pathlib import Path

from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://127.0.0.1:3010").rstrip("/")
EMAIL = os.environ.get("OW_EMAIL", "admin@openworkspace.local")
PASS = os.environ.get("OW_PASS", "")
OUT = Path(os.environ.get("OUT_DIR", str(Path(__file__).resolve().parent.parent / "docs")))
OUT.mkdir(parents=True, exist_ok=True)


def sign_in(page) -> None:
    page.goto(BASE + "/", wait_until="networkidle", timeout=60000)
    page.wait_for_timeout(800)
    page.locator('input[type="email"]').first.fill(EMAIL)
    page.locator('button[type="submit"]').first.click()
    page.wait_for_selector('input[type="password"]', timeout=15000)
    page.locator('input[type="password"]').first.fill(PASS)
    page.locator('button[type="submit"]').first.click()
    page.wait_for_load_state("networkidle", timeout=60000)
    page.wait_for_timeout(2500)


with sync_playwright() as p:
    browser = p.chromium.launch(headless=True, args=["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist"])
    ctx = browser.new_context(viewport={"width": 1440, "height": 900}, locale="de-DE")
    page = ctx.new_page()
    sign_in(page)
    page.screenshot(path=str(OUT / "preview.png"), full_page=False)
    storage = ctx.storage_state()
    ctx.close()

    mob = browser.new_context(
        viewport={"width": 390, "height": 844}, device_scale_factor=1,
        is_mobile=True, has_touch=True, locale="de-DE", storage_state=storage,
    )
    mp = mob.new_page()
    mp.goto(BASE + "/", wait_until="networkidle", timeout=60000)
    mp.wait_for_timeout(2500)
    mp.screenshot(path=str(OUT / "preview-mobile.png"), full_page=False)
    mob.close()
    browser.close()

for name in ("preview.png", "preview-mobile.png"):
    path = OUT / name
    print(f"{path}: {path.stat().st_size} Bytes")
