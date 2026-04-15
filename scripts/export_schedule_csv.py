import os
import json
import pandas as pd
import requests
def main():
    term_text = input("Enter term (fall/spring/summer/winter/current): ").strip()
    subject = input("Enter subject (optional, e.g. ENGL): ").strip()
    campus = input("Enter campus (optional, e.g. 380): ").strip()
    payload = {"term_text": term_text, "subject": subject, "campus": campus}
    r = requests.post("http://127.0.0.1:5000/api/schedule/sbctc", json=payload, timeout=30)
    r.raise_for_status()
    data = r.json()
    rows = data.get("data", [])
    df = pd.DataFrame(rows)
    out_dir = os.path.join("data", "processed", "schedules")
    os.makedirs(out_dir, exist_ok=True)
    out_path = os.path.join(out_dir, f"sbctc_schedule_{data.get('term_code','term')}.csv")
    df.to_csv(out_path, index=False, encoding="utf-8")
    print("Wrote:", out_path)
    print("Rows:", len(df))
if __name__ == "__main__":
    main()
