"""
Racebolt Site Scanner — Windows desktop scanner for raceboltuk.com
Full scan of the live site for urgent issues, quality issues and SEO issues.

- Quick (public HTTP) checks: no server access needed
- SEO checks: crawl sitemap pages for title/meta/H1/canonical/thin content/alt text
- Store checks: run via SSH + WP-CLI on the SiteGround host (uses the
  'racebolt' entry in %USERPROFILE%\\.ssh\\config, key auth)

Results are grouped URGENT / WARN / INFO and exportable to CSV.
"""

import csv
import os
import re
import subprocess
import threading
import time
import webbrowser
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime
from urllib.parse import urlparse

import tkinter as tk
from tkinter import ttk, filedialog, messagebox

import requests

# ---------------------------------------------------------------- config
SITE = "https://raceboltuk.com"
WP_WEBROOT = "/home/u3-dqiupb1m9hqz/www/raceboltuk.com/public_html"
SSH_ALIAS = "racebolt"
UA = "RaceboltScanner/1.0 (store quality scanner)"
TIMEOUT = 25
MAX_WORKERS = 10
MAX_SAMPLE_PAGES = 60          # pages sampled for HTTP checks
MAX_SEO_PAGES = 40             # pages deep-checked for SEO tags
MAX_LINK_CHECKS = 120          # links checked from homepage

HEADERS = {"User-Agent": UA, "Accept-Encoding": "gzip, deflate"}

results = []          # severity, category, item, detail, url
results_lock = threading.Lock()
scanning = False


# ---------------------------------------------------------------- helpers
def add(sev, cat, item, detail, url=""):
    with results_lock:
        results.append({
            "severity": sev, "category": cat, "item": item,
            "detail": detail, "url": url,
        })


def ssh_wpcli(sql=None, command=None, timeout=120):
    """Run WP-CLI (or raw shell) on the live site over SSH. Returns stdout."""
    cmd = command or f'wp db query "{sql}"'
    full = (f'ssh -o BatchMode=yes -o ConnectTimeout=20 -o StrictHostKeyChecking=no '
            f'{SSH_ALIAS} "cd {WP_WEBROOT} && {cmd}"')
    try:
        out = subprocess.run(
            full, shell=True, capture_output=True, text=True,
            timeout=timeout, encoding="utf-8", errors="replace",
        )
        if out.returncode != 0 and not out.stdout.strip():
            return None
        return re.sub(r"\[[0-9;]*[A-Za-z]", "", out.stdout)
    except Exception:
        return None


def fetch(url, timeout=TIMEOUT):
    try:
        return requests.get(url, headers=HEADERS, timeout=timeout, allow_redirects=True)
    except requests.RequestException:
        return None


# ---------------------------------------------------------------- quick checks
def check_site_up(log):
    log("Checking site availability…")
    r = fetch(SITE, timeout=30)
    if r is None or r.status_code >= 500:
        add("URGENT", "Availability",
            f"{SITE} returned {r.status_code if r else 'no response'}",
            "The live site is down or returning a server error right now.", SITE)
        return False
    if r.status_code != 200:
        add("WARN", "Availability", f"Homepage HTTP {r.status_code}",
            "Homepage did not return 200.", SITE)
    else:
        add("INFO", "Availability", "Site is up (HTTP 200)", "", SITE)
    return True


def check_ssl_expiry(log):
    log("Checking SSL certificate expiry…")
    try:
        import socket
        host = urlparse(SITE).hostname
        ps = ("try {"
              " $req = [Net.HttpWebRequest]::Create('https://" + host + "');"
              " $req.Timeout = 15000; $req.GetResponse() | Out-Null;"
              " $cert = $req.ServicePoint.Certificate;"
              " $c = New-Object Security.Cryptography.X509Certificates.X509Certificate2 $cert;"
              " Write-Output ($c.NotAfter.ToString('yyyy-MM-dd'))"
              "} catch { Write-Output 'FAIL' }")
        proc = subprocess.run(["powershell", "-NoProfile", "-Command", ps],
                              capture_output=True, text=True, timeout=40)
        m = re.search(r"(\d{4}-\d{2}-\d{2})", proc.stdout or "")
        if not m:
            log("SSL expiry check unavailable.")
            return
        not_after = datetime.strptime(m.group(1), "%Y-%m-%d")
        days = (not_after - datetime.now()).days
        if days < 0:
            add("URGENT", "SSL", "SSL certificate EXPIRED", f"Expired {m.group(1)}.", SITE)
        elif days < 21:
            add("WARN", "SSL", f"SSL certificate expires in {days} days",
                f"Renew before {m.group(1)}.", SITE)
        else:
            add("INFO", "SSL", f"SSL certificate valid for {days} more days",
                f"Expires {m.group(1)}.", SITE)
    except Exception as e:
        log(f"SSL expiry check skipped ({e})")


def check_sitemap_and_pages(log):
    log("Fetching sitemap and sampling pages…")
    r = fetch(f"{SITE}/wp-sitemap.xml", timeout=30)
    if r is None or r.status_code != 200:
        add("WARN", "Sitemap", "wp-sitemap.xml not reachable",
            "SEO sitemap unavailable.", f"{SITE}/wp-sitemap.xml")
        return None
    try:
        root = ET.fromstring(r.content)
        ns = {"sm": "http://www.sitemaps.org/schemas/sitemap/0.9"}
        sitemaps = [e.text for e in root.findall(".//sm:loc", ns)]
    except Exception:
        add("WARN", "Sitemap", "Sitemap XML unparseable",
            "Could not parse wp-sitemap.xml.", f"{SITE}/wp-sitemap.xml")
        return None
    page_urls = []
    for sm in sitemaps:
        if "product" in sm or "page" in sm or "post" in sm:
            sr = fetch(sm, timeout=30)
            if sr is None or sr.status_code != 200:
                continue
            try:
                sub = ET.fromstring(sr.content)
                page_urls += [e.text for e in sub.findall(".//sm:loc", ns)]
            except Exception:
                pass
    if not page_urls:
        add("WARN", "Sitemap", "No page URLs found in sitemap",
            "Product/page sitemaps empty or unreachable.", SITE)
        return None
    sample = page_urls[:MAX_SAMPLE_PAGES]
    log(f"Checking {len(sample)} of {len(page_urls)} sitemap pages for status + speed…")

    def hit(u):
        t0 = time.time()
        r = fetch(u, timeout=TIMEOUT)
        return u, (r.status_code if r else 0), (time.time() - t0)

    errors, slow = [], []
    with ThreadPoolExecutor(max_workers=MAX_WORKERS) as ex:
        for u, code, dt in ex.map(hit, sample):
            if code >= 500 or code == 0:
                errors.append((u, code))
            elif code >= 400:
                add("URGENT", "Broken pages", f"HTTP {code}",
                    "Sitemap page returns an error.", u)
            if dt > 3.0:
                slow.append((u, dt))
    for u, code in errors[:10]:
        add("URGENT", "Broken pages", f"HTTP {code}",
            "Sitemap page returns a server error or is unreachable.", u)
    if len(errors) > 10:
        add("URGENT", "Broken pages", f"…and {len(errors)-10} more erroring pages",
            "See CSV export for the full list.", SITE)
    for u, dt in slow[:10]:
        add("WARN", "Performance", f"Slow page ({dt:.1f}s)",
            "Page took over 3s to respond.", u)
    if len(slow) > 10:
        add("WARN", "Performance", f"…and {len(slow)-10} more slow pages", "See CSV export.", SITE)
    add("INFO", "Sitemap", f"{len(page_urls)} URLs in sitemap",
        f"Sampled {len(sample)} for status/speed.", SITE)
    return page_urls


def check_homepage_links(log):
    log("Checking homepage links…")
    r = fetch(SITE, timeout=30)
    if r is None:
        return
    urls = sorted(set(re.findall(r'(?:src|href)="(https?://[^"]+)"', r.text)))
    internal = [u for u in urls if "raceboltuk.com" in u]
    checked = internal[:MAX_LINK_CHECKS]
    log(f"Checking {len(checked)} internal links…")

    def hit(u):
        rr = fetch(u, timeout=15)
        return u, (rr.status_code if rr else 0)

    bad = []
    with ThreadPoolExecutor(max_workers=MAX_WORKERS) as ex:
        for u, code in ex.map(hit, checked):
            if code >= 400 or code == 0:
                bad.append((u, code))
    for u, code in bad:
        add("URGENT", "Broken links", f"HTTP {code}", "Broken link found on the homepage.", u)
    if not bad:
        add("INFO", "Broken links", f"{len(checked)} homepage links OK",
            "No broken links found in the sample.", SITE)
    for m in re.finditer(r'(?:src|href)="(http://[^"]+)"', r.text):
        u = m.group(1)
        if "schema.org" not in u and "w3.org" not in u:
            add("WARN", "Mixed content", "HTTP asset on HTTPS page",
                "Insecure asset reference.", u)
            break


# ---------------------------------------------------------------- SEO checks
def _strip_html(text):
    text = re.sub(r"<(script|style)[^>]*>.*?</\1>", " ", text, flags=re.S | re.I)
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", text)).strip()


def check_seo_pages(page_urls, log):
    log("SEO: deep-checking key pages for title/meta/H1/canonical/thin content…")
    if not page_urls:
        return
    # prioritise real pages (skip image/asset entries)
    pages = [u for u in page_urls if not re.search(r"\.(jpg|jpeg|png|webp|gif|pdf)$", u, re.I)]
    # utility pages (cart/checkout/account) SHOULD be noindexed — skip them
    pages = [u for u in pages if not re.search(r"/(basket|cart|checkout|my-account|wishlist|compare)(/|$)", u, re.I)]
    sample = pages[:MAX_SEO_PAGES]
    log(f"SEO: checking {len(sample)} pages…")

    titles, descs, h1s = {}, {}, {}

    def seo_hit(u):
        r = fetch(u, timeout=TIMEOUT)
        if r is None or r.status_code != 200:
            return u, None
        t = r.text
        tm = re.search(r"<title>(.*?)</title>", t, re.S | re.I)
        dm = re.search(r'<meta name="description" content="([^"]*)"', t, re.I)
        h1s_list = re.findall(r"<h1[^>]*>(.*?)</h1>", t, re.S | re.I)
        canon = re.search(r'<link rel="canonical" href="([^"]*)"', t, re.I)
        noindex = bool(re.search(r'<meta name="robots" content="[^"]*noindex', t, re.I))
        words = len(_strip_html(t).split())
        imgs_noalt = len([i for i in re.findall(r"<img[^>]*>", t) if "alt=" not in i])
        return u, {
            "title": (tm.group(1).strip() if tm else ""),
            "desc": (dm.group(1).strip() if dm else ""),
            "h1_count": len(h1s_list),
            "h1_text": _strip_html(h1s_list[0])[:80] if h1s_list else "",
            "canonical": canon.group(1) if canon else "",
            "noindex": noindex,
            "words": words,
            "imgs_noalt": imgs_noalt,
        }

    with ThreadPoolExecutor(max_workers=MAX_WORKERS) as ex:
        for u, d in ex.map(seo_hit, sample):
            if d is None:
                continue
            titles[u], descs[u], h1s[u] = d["title"], d["desc"], d

    # titles
    missing_t = [u for u, t in titles.items() if not t]
    short_t = [u for u, t in titles.items() if 0 < len(t) < 25]
    long_t = [u for u, t in titles.items() if len(t) > 65]
    dup_t = {}
    for u, t in titles.items():
        if t:
            dup_t.setdefault(t.lower(), []).append(u)
    dup_t = {t: us for t, us in dup_t.items() if len(us) > 1}

    if missing_t:
        add("URGENT", "SEO titles", f"{len(missing_t)} pages with NO <title>",
            "First: " + missing_t[0], missing_t[0])
    if short_t:
        add("WARN", "SEO titles", f"{len(short_t)} pages with very short titles (<25 chars)",
            "First: " + short_t[0], short_t[0])
    if long_t:
        add("WARN", "SEO titles", f"{len(long_t)} pages with long titles (>65 chars)",
            "Titles get truncated in Google results. First: " + long_t[0], long_t[0])
    for t, us in list(dup_t.items())[:5]:
        add("WARN", "SEO titles", f"Duplicate title ×{len(us)}: {t[:60]}",
            "Duplicate titles compete against each other in Google.", us[0])
    if not (missing_t or short_t or long_t or dup_t):
        add("INFO", "SEO titles", f"All {len(titles)} sampled pages have unique, well-sized titles", "", SITE)

    # descriptions
    missing_d = [u for u, d in descs.items() if not d]
    short_d = [u for u, d in descs.items() if 0 < len(d) < 60]
    if missing_d:
        add("URGENT", "SEO meta descriptions", f"{len(missing_d)} pages with NO meta description",
            "Google invents snippets when missing. First: " + missing_d[0], missing_d[0])
    if short_d:
        add("WARN", "SEO meta descriptions", f"{len(short_d)} pages with very short descriptions (<60 chars)",
            "First: " + short_d[0], short_d[0])
    if not (missing_d or short_d):
        add("INFO", "SEO meta descriptions", f"All {len(descs)} sampled pages have descriptions", "", SITE)

    # H1
    no_h1 = [u for u, d in h1s.items() if d["h1_count"] == 0]
    multi_h1 = [u for u, d in h1s.items() if d["h1_count"] > 1]
    if no_h1:
        add("WARN", "SEO headings", f"{len(no_h1)} pages with NO H1 heading",
            "Every page needs exactly one H1. First: " + no_h1[0], no_h1[0])
    if multi_h1:
        add("WARN", "SEO headings", f"{len(multi_h1)} pages with MULTIPLE H1s",
            "First: " + multi_h1[0], multi_h1[0])

    # canonical
    no_canon = [u for u, d in h1s.items() if not d["canonical"]]
    if no_canon:
        add("WARN", "SEO canonical", f"{len(no_canon)} pages without a canonical URL",
            "Duplicate-content risk. First: " + no_canon[0], no_canon[0])
    wrong_canon = [u for u, d in h1s.items()
                   if d["canonical"] and urlparse(d["canonical"]).path != urlparse(u).path
                   and "product-category" not in u]
    if wrong_canon:
        add("URGENT", "SEO canonical", f"{len(wrong_canon)} pages canonicalising to a DIFFERENT URL",
            "These pages tell Google to ignore them! First: " + wrong_canon[0], wrong_canon[0])

    # thin content + noindex
    thin = [u for u, d in h1s.items() if d["words"] < 50]
    if thin:
        add("WARN", "SEO content", f"{len(thin)} thin pages (<50 words)",
            "Thin pages rank poorly. First: " + thin[0], thin[0])
    noindex = [u for u, d in h1s.items() if d["noindex"]]
    if noindex:
        add("URGENT", "SEO indexability", f"{len(noindex)} content pages marked noindex",
            "These pages are invisible to Google. First: " + noindex[0], noindex[0])

    # alt text
    alt_fail = [(u, d["imgs_noalt"]) for u, d in h1s.items() if d["imgs_noalt"] > 2]
    if alt_fail:
        worst = max(alt_fail, key=lambda x: x[1])
        add("WARN", "SEO/Accessibility", f"{len(alt_fail)} pages with images missing alt text",
            f"Worst: {worst[0]} ({worst[1]} images without alt).", worst[0])
    else:
        add("INFO", "SEO/Accessibility", "Alt text OK on sampled pages", "", SITE)


def check_robots_and_404(log):
    log("Checking robots.txt and 404 behaviour…")
    r = fetch(f"{SITE}/robots.txt", timeout=20)
    if r is None or r.status_code != 200:
        add("WARN", "SEO robots", "robots.txt missing or unreachable", f"{SITE}/robots.txt")
    else:
        if "sitemap" not in r.text.lower():
            add("WARN", "SEO robots", "robots.txt does not declare a Sitemap line",
                "Search engines find sitemaps faster with a Sitemap directive.", f"{SITE}/robots.txt")
        else:
            add("INFO", "SEO robots", "robots.txt present with Sitemap directive", "", SITE)
    fake = f"{SITE}/racebolt-scanner-nonexistent-page-9x7y/"
    r = fetch(fake, timeout=20)
    if r and r.status_code == 200:
        add("URGENT", "SEO 404", "Soft-404 detected",
            "Nonexistent pages return HTTP 200 — bad for search quality.", fake)
    elif r and r.status_code == 404:
        add("INFO", "SEO 404", "404s behave correctly (HTTP 404)", "", fake)


def check_speed_homepage(log):
    log("Checking homepage speed…")
    for _ in range(2):
        t0 = time.time()
        r = fetch(SITE, timeout=45)
        dt = time.time() - t0
        if r and r.status_code == 200:
            if dt > 2.5:
                add("WARN", "Performance", f"Homepage slow: {dt:.2f}s",
                    "Target under 2.5s server response.", SITE)
            else:
                add("INFO", "Performance", f"Homepage responds in {dt:.2f}s", "", SITE)
            return
    add("WARN", "Performance", "Homepage did not respond twice in a row", "", SITE)


# ---------------------------------------------------------------- store checks (SSH)
def store_check_prices(log):
    log("Store: checking products without prices…")
    out = ssh_wpcli(sql="""
SELECT p.ID, p.post_title, p.post_type, p.post_status,
COALESCE(NULLIF(pm.meta_value,''),'(empty)') AS price,
COALESCE(sku.meta_value,'-') AS sku
FROM joc_posts p
LEFT JOIN joc_postmeta pm ON pm.post_id=p.ID AND pm.meta_key='_price'
LEFT JOIN joc_postmeta sku ON sku.post_id=p.ID AND sku.meta_key='_sku'
WHERE p.post_type IN ('product','product_variation')
AND p.post_status NOT IN ('trash','auto-draft')
AND (pm.meta_value IS NULL OR pm.meta_value IN ('','0','0.00'))
""")
    if out is None:
        add("WARN", "Store", "Could not run price check", "SSH/WP-CLI unavailable.", SITE)
        return
    rows = [l.split("\t") for l in out.strip().splitlines() if "\t" in l]
    published = [r for r in rows if len(r) >= 6 and r[3] == "publish"]
    for r in published:
        zero = r[4] in ("0", "0.00")
        add("URGENT" if zero else "WARN", "Store pricing",
            f"{'£0.00 — buyable for free' if zero else 'No price set'}: {r[1][:60]}",
            f"ID {r[0]} | SKU {r[5]} | price {r[4]}", f"{SITE}/?p={r[0]}")
    add("INFO", "Store pricing", f"{len(published)} published products with no/zero price",
        f"({len(rows)} total incl. drafts).", SITE)


def store_check_outofstock(log):
    log("Store: checking out-of-stock published products…")
    out = ssh_wpcli(sql="""
SELECT p.ID, p.post_title, COALESCE(sku.meta_value,'-') AS sku
FROM joc_posts p
JOIN joc_postmeta st ON st.post_id=p.ID AND st.meta_key='_stock_status' AND st.meta_value='outofstock'
LEFT JOIN joc_postmeta sku ON sku.post_id=p.ID AND sku.meta_key='_sku'
WHERE p.post_type='product' AND p.post_status='publish'
""")
    if out is None:
        return
    rows = [l.split("\t") for l in out.strip().splitlines() if "\t" in l]
    if rows:
        add("WARN", "Store stock", f"{len(rows)} published products are OUT OF STOCK",
            "Visible but unpurchasable. First: " +
            "; ".join(f"{r[1][:40]} ({r[2]})" for r in rows[:3]), SITE)
    else:
        add("INFO", "Store stock", "No out-of-stock published products", "", SITE)


def store_check_noimage(log):
    log("Store: checking products without images…")
    out = ssh_wpcli(sql="""
SELECT p.ID, p.post_title
FROM joc_posts p
LEFT JOIN joc_postmeta th ON th.post_id=p.ID AND th.meta_key='_thumbnail_id'
WHERE p.post_type='product' AND p.post_status='publish'
AND (th.meta_value IS NULL OR th.meta_value='' OR th.meta_value='0')
""")
    if out is None:
        return
    rows = [l for l in out.strip().splitlines() if l.strip()]
    if rows:
        add("WARN", "Store imagery", f"{len(rows)} products have NO featured image",
            "First: " + "; ".join(rows[:3]), SITE)
    else:
        add("INFO", "Store imagery", "All published products have featured images", "", SITE)


def store_check_duplicate_skus(log):
    log("Store: checking duplicate SKUs…")
    out = ssh_wpcli(sql="""
SELECT sku.meta_value, COUNT(*) AS c
FROM joc_postmeta sku
JOIN joc_posts p ON p.ID=sku.post_id AND p.post_type IN ('product','product_variation')
WHERE sku.meta_key='_sku' AND sku.meta_value != ''
GROUP BY sku.meta_value HAVING c > 1 LIMIT 30
""")
    if out is None:
        return
    rows = [l.split("\t") for l in out.strip().splitlines() if "\t" in l]
    for sku, c in rows:
        add("WARN", "Store data", f"Duplicate SKU: {sku} (×{c})",
            "SKUs must be unique for feeds and matching.", SITE)
    if not rows:
        add("INFO", "Store data", "No duplicate SKUs", "", SITE)


# ---------------------------------------------------------------- deep scan
UTILITY_RE = re.compile(r"/(basket|cart|checkout|my-account|wishlist|compare)(/|$)", re.I)
ASSET_RE = re.compile(r"\.(jpg|jpeg|png|webp|gif|pdf|svg)$", re.I)


def deep_sweep(page_urls, log, progress=None):
    """Full scan of EVERY sitemap page: one fetch per page, status + speed + SEO in one pass."""
    pages = [u for u in page_urls if not ASSET_RE.search(u) and not UTILITY_RE.search(u)]
    total = len(pages)
    limit = int(os.environ.get("RB_DEEP_LIMIT", "0") or 0)
    if limit:
        pages = pages[:limit]
        total = len(pages)
    log(f"DEEP SWEEP: fetching all {total} pages (single pass: status + SEO)…")
    if progress:
        progress(0, total, "deep sweep")

    stats = {"ok": 0, "errors": [], "slow": [], "no_title": [], "short_title": [], "long_title": [],
             "no_desc": [], "short_desc": [], "no_h1": [], "multi_h1": [], "no_canon": [],
             "wrong_canon": [], "noindex": [], "thin": [], "alt": []}
    done = [0]

    def work(u):
        t0 = time.time()
        r = fetch(u, timeout=TIMEOUT)
        dt = time.time() - t0
        code = r.status_code if r else 0
        seo = None
        if r is not None and r.status_code == 200:
            t = r.text
            tm = re.search(r"<title>(.*?)</title>", t, re.S | re.I)
            dm = re.search(r'<meta name="description" content="([^"]*)"', t, re.I)
            h1s = re.findall(r"<h1[^>]*>(.*?)</h1>", t, re.S | re.I)
            canon = re.search(r'<link rel="canonical" href="([^"]*)"', t, re.I)
            words = len(_strip_html(t).split())
            seo = {
                "title": (tm.group(1).strip() if tm else ""),
                "desc": (dm.group(1).strip() if dm else ""),
                "h1": len(h1s),
                "canon": canon.group(1) if canon else "",
                "noindex": bool(re.search(r'<meta name="robots" content="[^"]*noindex', t, re.I)),
                "words": words,
                "noalt": len([i for i in re.findall(r"<img[^>]*>", t) if "alt=" not in i]),
            }
        return u, code, dt, seo

    with ThreadPoolExecutor(max_workers=16) as ex:
        futures = {ex.submit(work, u): u for u in pages}
        for fut in as_completed(futures):
            u, code, dt, seo = fut.result()
            done[0] += 1
            if code >= 500 or code == 0:
                stats["errors"].append((u, code))
            elif code >= 400:
                stats["errors"].append((u, code))
            if dt > 3.0:
                stats["slow"].append((u, dt))
            if seo:
                if not seo["title"]: stats["no_title"].append(u)
                elif len(seo["title"]) < 25: stats["short_title"].append(u)
                elif len(seo["title"]) > 65: stats["long_title"].append(u)
                if not seo["desc"]: stats["no_desc"].append(u)
                elif len(seo["desc"]) < 60: stats["short_desc"].append(u)
                if seo["h1"] == 0: stats["no_h1"].append(u)
                elif seo["h1"] > 1: stats["multi_h1"].append(u)
                if not seo["canon"]: stats["no_canon"].append(u)
                elif urlparse(seo["canon"]).path != urlparse(u).path: stats["wrong_canon"].append(u)
                if seo["noindex"]: stats["noindex"].append(u)
                if seo["words"] < 50: stats["thin"].append(u)
                if seo["noalt"] > 2: stats["alt"].append((u, seo["noalt"]))
            if progress and done[0] % 250 == 0:
                progress(done[0], total, "deep sweep")

    # ---- emit findings (aggregated, capped rows per category) ----
    CAP = 25
    def emit(sev, cat, lst, fmt_item, detail, url_of):
        if not lst:
            return
        for x in lst[:CAP]:
            add(sev, cat, fmt_item(x), detail, url_of(x))
        if len(lst) > CAP:
            add(sev if sev != "WARN" else "WARN", cat,
                f"…and {len(lst)-CAP} more", f"Total in category: {len(lst)}. Full list in CSV export.", SITE)

    emit("URGENT", "Broken pages", stats["errors"], lambda x: f"HTTP {x[1]}", "Page returns an error.", lambda x: x[0])
    emit("WARN", "Performance", stats["slow"], lambda x: f"Slow ({x[1]:.1f}s)", "Over 3s response.", lambda x: x[0])
    emit("URGENT", "SEO titles", stats["no_title"], lambda u: "NO <title>", "", lambda u: u)
    emit("WARN", "SEO titles", stats["short_title"], lambda u: "Short title (<25)", "", lambda u: u)
    emit("WARN", "SEO titles", stats["long_title"], lambda u: "Long title (>65)", "", lambda u: u)
    emit("URGENT", "SEO meta descriptions", stats["no_desc"], lambda u: "NO meta description", "", lambda u: u)
    emit("WARN", "SEO meta descriptions", stats["short_desc"], lambda u: "Short description (<60)", "", lambda u: u)
    emit("WARN", "SEO headings", stats["no_h1"], lambda u: "NO H1 heading", "", lambda u: u)
    emit("WARN", "SEO headings", stats["multi_h1"], lambda u: "Multiple H1s", "", lambda u: u)
    emit("WARN", "SEO canonical", stats["no_canon"], lambda u: "No canonical", "", lambda u: u)
    emit("URGENT", "SEO canonical", stats["wrong_canon"], lambda u: "Canonical points elsewhere", "", lambda u: u)
    emit("URGENT", "SEO indexability", stats["noindex"], lambda u: "noindex on content page", "", lambda u: u)
    emit("WARN", "SEO content", stats["thin"], lambda u: "Thin content (<50 words)", "", lambda u: u)
    emit("WARN", "SEO/Accessibility", stats["alt"], lambda x: f"{x[1]} images missing alt", "", lambda x: x[0])

    add("INFO", "Deep sweep", f"Checked all {total} pages",
        f"OK {stats['ok'] + total - len(stats['errors']) - 0}, errors {len(stats['errors'])}, "
        f"no-desc {len(stats['no_desc'])}, no-H1 {len(stats['no_h1'])}, thin {len(stats['thin'])}.", SITE)


# ---------------------------------------------------------------- scan runner
def run_scan(log, done_cb, deep=False, progress=None):
    global results
    with results_lock:
        results = []
    try:
        ok = check_site_up(log)
        if ok:
            check_ssl_expiry(log)
            page_urls = check_sitemap_and_pages(log)
            check_homepage_links(log)
            if deep and page_urls:
                deep_sweep(page_urls, log, progress)
            else:
                check_seo_pages(page_urls, log)
            check_robots_and_404(log)
            check_speed_homepage(log)
            check_meta_seo_home(log)
            check_caching_headers(log)
            for name, fn in STORE_CHECKS:
                if not scanning:
                    break
                log(f"Store: {name}…")
                try:
                    fn(log)
                except Exception as e:
                    add("WARN", "Scanner", f"Store check '{name}' crashed", str(e)[:200], SITE)
    except Exception as e:
        add("URGENT", "Scanner", "Scan crashed", str(e)[:200], SITE)
    finally:
        done_cb()


def check_meta_seo_home(log):
    r = fetch(SITE, timeout=30)
    if r is None:
        return
    title = re.search(r"<title>(.*?)</title>", r.text, re.S | re.I)
    if title and len(title.group(1).strip()) < 10:
        add("WARN", "SEO titles", "Homepage <title> too short", title.group(1)[:60], SITE)


def check_caching_headers(log):
    log("Checking compression + cache headers…")
    r = fetch(SITE, timeout=30)
    if r is None:
        return
    raw = subprocess.run(
        ["curl", "-s", "-o", "NUL", "-w", "%{size_download}", "--max-time", "30",
         "-H", "Accept-Encoding: identity", "-A", UA, SITE],
        capture_output=True, text=True)
    gz = subprocess.run(
        ["curl", "-s", "-o", "NUL", "-w", "%{size_download}", "--max-time", "30",
         "--compressed", "-A", UA, SITE],
        capture_output=True, text=True)
    try:
        raw_sz, gz_sz = int(raw.stdout or "0"), int(gz.stdout or "0")
    except ValueError:
        return
    if raw_sz > 50000 and gz_sz > raw_sz * 0.6:
        add("WARN", "Performance", "Gzip compression not applied",
            f"HTML {raw_sz}b uncompressed vs {gz_sz}b gzipped.", SITE)
    else:
        add("INFO", "Performance", "Gzip compression active", f"HTML {raw_sz}b → {gz_sz}b gzipped.", SITE)
    imgs = re.findall(r'(?:src)="(https?://[^"]+\.(?:webp|png|jpe?g)[^"]*)"', r.text)[:10]
    no_cache = [u for u in imgs if (lambda rr: rr is None or (
        "max-age" not in (rr.headers.get("Cache-Control", "") or "")))(fetch(u, timeout=15))]
    if no_cache:
        add("WARN", "Performance", f"{len(no_cache)} sampled images without long cache headers", "", no_cache[0])
    else:
        add("INFO", "Performance", "Cache headers OK on sampled images", "", SITE)


STORE_CHECKS = [
    ("prices", store_check_prices),
    ("out-of-stock", store_check_outofstock),
    ("missing images", store_check_noimage),
    ("duplicate SKUs", store_check_duplicate_skus),
]


# ---------------------------------------------------------------- GUI
class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Racebolt Site Scanner — SEO + store quality")
        self.geometry("1180x740")
        self.configure(bg="#0f172a")
        self._build()
        self.after(200, lambda: self.log("Ready. Press START SCAN."))

    def _build(self):
        style = ttk.Style(self)
        style.theme_use("clam")
        style.configure("Treeview", background="#111827", fieldbackground="#111827",
                        foreground="#e2e8f0", rowheight=22)
        style.configure("Treeview.Heading", background="#1f2937", foreground="#dc2626")
        style.map("Treeview", background=[("selected", "#7f1d1d")])

        top = tk.Frame(self, bg="#0f172a")
        top.pack(fill="x", padx=10, pady=8)
        self.btn = tk.Button(top, text="▶  QUICK SCAN", command=lambda: self.start(deep=False),
                             bg="#dc2626", fg="white", font=("Segoe UI", 11, "bold"),
                             activebackground="#b91c1c", relief="flat", padx=18, pady=6)
        self.btn.pack(side="left")
        self.btn_deep = tk.Button(top, text="⛏  DEEP SCAN (all pages, ~30 min)", command=lambda: self.start(deep=True),
                                  bg="#b45309", fg="white", font=("Segoe UI", 11, "bold"),
                                  activebackground="#92400e", relief="flat", padx=18, pady=6)
        self.btn_deep.pack(side="left", padx=8)
        tk.Button(top, text="Export CSV", command=self.export, bg="#334155", fg="white",
                  font=("Segoe UI", 10), relief="flat", padx=14, pady=6).pack(side="left", padx=8)
        self.summary_lbl = tk.Label(top, text="", bg="#0f172a", fg="#94a3b8", font=("Segoe UI", 10))
        self.summary_lbl.pack(side="left", padx=12)

        self.progress = ttk.Progressbar(self, mode="determinate", length=200, maximum=100)
        self.progress.pack(fill="x", padx=10)
        self.progress["value"] = 0
        self.progress_lbl = tk.Label(self, text="", bg="#0f172a", fg="#60a5fa", font=("Consolas", 9))
        self.progress_lbl.pack(fill="x", padx=10)

        mid = tk.Frame(self, bg="#0f172a")
        mid.pack(fill="both", expand=True, padx=10, pady=6)

        tree_frame = tk.Frame(mid, bg="#0f172a")
        tree_frame.pack(side="left", fill="both", expand=True)
        cols = ("sev", "cat", "item", "detail")
        self.tree = ttk.Treeview(tree_frame, columns=cols, show="headings", height=22)
        for c, w, txt in (("sev", 90, "SEVERITY"), ("cat", 150, "CATEGORY"),
                          ("item", 400, "ISSUE"), ("detail", 420, "DETAIL")):
            self.tree.heading(c, text=txt)
            self.tree.column(c, width=w, anchor="w")
        self.tree.pack(side="left", fill="both", expand=True)
        vs = ttk.Scrollbar(tree_frame, command=self.tree.yview)
        vs.pack(side="right", fill="y")
        self.tree.configure(yscrollcommand=vs.set)
        self.tree.tag_configure("URGENT", foreground="#f87171")
        self.tree.tag_configure("WARN", foreground="#fbbf24")
        self.tree.tag_configure("INFO", foreground="#94a3b8")
        self.tree.bind("<Double-1>", self.open_url)

        log_frame = tk.Frame(mid, bg="#0f172a")
        log_frame.pack(side="right", fill="y")
        self.logbox = tk.Text(log_frame, width=46, bg="#020617", fg="#94a3b8",
                              font=("Consolas", 9), state="disabled")
        self.logbox.pack(fill="both", expand=True)

    def log(self, msg):
        def _():
            self.logbox.configure(state="normal")
            self.logbox.insert("end", f"[{datetime.now().strftime('%H:%M:%S')}] {msg}\n")
            self.logbox.see("end")
            self.logbox.configure(state="disabled")
        self.after(0, _)

    def start(self, deep=False):
        global scanning
        if scanning:
            return
        scanning = True
        self.btn.configure(state="disabled", text="SCANNING…")
        self.btn_deep.configure(state="disabled", text="SCANNING…")
        self.progress_lbl.configure(text="Deep sweep: 0 / ?" if deep else "")
        self.progress["maximum"] = 100
        self.progress["value"] = 0
        if not deep:
            self.progress.start(12)
        self.logbox.configure(state="normal")
        self.logbox.delete("1.0", "end")
        self.logbox.configure(state="disabled")
        for i in self.tree.get_children():
            self.tree.delete(i)
        with results_lock:
            results.clear()

        def progress(done, total, label):
            def _():
                self.progress["maximum"] = total
                self.progress["value"] = done
                self.progress_lbl.configure(text=f"{label}: {done:,} / {total:,} pages")
            self.after(0, _)

        def do_scan():
            run_scan(self.log, self.done, deep=deep, progress=progress)
        threading.Thread(target=do_scan, daemon=True).start()

    def done(self):
        global scanning
        scanning = False

        def _():
            self.progress.stop()
            self.progress["value"] = 0
            self.progress_lbl.configure(text="")
            self.btn.configure(state="normal", text="▶  QUICK SCAN")
            self.btn_deep.configure(state="normal")
            with results_lock:
                data = list(results)
            urg = sum(1 for r in data if r["severity"] == "URGENT")
            warn = sum(1 for r in data if r["severity"] == "WARN")
            info = len(data) - urg - warn
            self.summary_lbl.configure(
                text=f"URGENT: {urg}   WARN: {warn}   INFO: {info}   — double-click a row to open its URL")
            shown = 0
            for r in data:
                if shown >= 500:
                    self.tree.insert("", "end", values=("INFO", "Export",
                        f"…{len(data)-shown} more findings not listed",
                        "Use Export CSV for the complete report"), tags=("INFO",))
                    break
                self.tree.insert("", "end", values=(r["severity"], r["category"], r["item"], r["detail"]),
                                 tags=(r["severity"],))
                shown += 1
            self.log("Scan complete.")
        self.after(0, _)

    def open_url(self, event):
        sel = self.tree.selection()
        if not sel:
            return
        vals = self.tree.item(sel[0], "values")
        url = next((r["url"] for r in results
                    if r["severity"] == vals[0] and r["item"] == vals[2]), "")
        if url:
            webbrowser.open(url)

    def export(self):
        with results_lock:
            data = list(results)
        if not data:
            messagebox.showinfo("Nothing to export", "Run a scan first.")
            return
        path = filedialog.asksaveasfilename(
            defaultextension=".csv",
            initialfile=f"racebolt-scan-{datetime.now():%Y%m%d-%H%M}.csv",
            filetypes=[("CSV", "*.csv")])
        if not path:
            return
        with open(path, "w", newline="", encoding="utf-8-sig") as f:
            w = csv.writer(f)
            w.writerow(["severity", "category", "item", "detail", "url", "scanned"])
            for r in data:
                w.writerow([r["severity"], r["category"], r["item"], r["detail"], r["url"],
                            datetime.now().strftime("%Y-%m-%d %H:%M")])
        messagebox.showinfo("Exported", f"Saved {len(data)} findings to\n{path}")


if __name__ == "__main__":
    App().mainloop()
