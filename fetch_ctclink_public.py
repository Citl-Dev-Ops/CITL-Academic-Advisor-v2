import requests

CTCLINK_BASE = "https://csprd.ctclink.us"
SEARCH_PATH = "/psc/csprd/EMPLOYEE/PSFT_CS/s/WEBLIB_HCX_CM.H_CLASS_SEARCH.FieldFormula.IScript_Main"

DEFAULT_PARAMS = {
    "institution": "WA270",
    "term": "2261",
    "enrl_stat": "",
    "crse_attr": "",
    "crse_attr_value": "",
    "page": "1",
}

def fetch_ctclink_public(params=None, timeout=30):
    """
    Public (anonymous) session flow:
    1) GET the search page once to receive session + CSRF cookies
    2) GET again (or fetch the results endpoint) with the same session
    """
    s = requests.Session()

    # Step 1: establish anonymous session cookies
    url = CTCLINK_BASE + SEARCH_PATH
    p = dict(DEFAULT_PARAMS)
    if params:
        p.update({k: v for k, v in params.items() if v is not None})

    headers = {
        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "Accept-Language": "en-US,en;q=0.5",
        "User-Agent": "Mozilla/5.0",
        "Referer": url + "?institution=WA270",
    }

    r1 = s.get(url, params={"institution": p["institution"]}, headers=headers, timeout=timeout)
    r1.raise_for_status()

    # Step 2: fetch the page with the real query parameters (still anonymous, but now with cookies)
    r2 = s.get(url, params=p, headers=headers, timeout=timeout)
    r2.raise_for_status()
    return r2.text
