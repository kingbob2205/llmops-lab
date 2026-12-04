"""Live prices from the Cloud Billing Catalog API for us-central1: L4, G2, E2 and disks.
Run: python3 -I gpu_prices.py   (needs cloudbilling.googleapis.com enabled in the lab project)"""
import json, subprocess, urllib.request, urllib.parse
PROJECT, REGION = "hazav-ai-infra-lab", "us-central1"
WANT = ("Nvidia L4 GPU", "G2 Instance", "Spot Preemptible G2 Instance", "E2 Instance",
        "Spot Preemptible E2 Instance", "Balanced PD Capacity", "Storage PD Capacity")
tok = subprocess.check_output(["gcloud", "auth", "print-access-token"]).decode().strip()
base = "https://cloudbilling.googleapis.com/v1/services/6F81-5844-456A/skus"  # Compute Engine
page, rows = "", []
while True:
    q = {"currencyCode": "USD", "pageSize": "5000", **({"pageToken": page} if page else {})}
    req = urllib.request.Request(base + "?" + urllib.parse.urlencode(q),
                                 headers={"Authorization": "Bearer " + tok, "x-goog-user-project": PROJECT})
    d = json.load(urllib.request.urlopen(req))
    for s in d.get("skus", []):
        if REGION in s.get("serviceRegions", []) and s["description"].startswith(WANT):
            p = s["pricingInfo"][0]["pricingExpression"]
            r = p["tieredRates"][-1]["unitPrice"]
            rows.append((s["description"], p["usageUnit"], int(r.get("units", "0")) + r.get("nanos", 0) / 1e9))
    page = d.get("nextPageToken", "")
    if not page:
        break
price = {desc: v for desc, _, v in rows}
for desc, unit, v in sorted(rows):
    print(f"{v:9.5f} USD/{unit:7} {desc}")
g = lambda k: price[k + " running in Americas"]
spot = g("Nvidia L4 GPU attached to Spot Preemptible VMs") + 4 * g("Spot Preemptible G2 Instance Core") + 16 * g("Spot Preemptible G2 Instance Ram")
ond = g("Nvidia L4 GPU") + 4 * g("G2 Instance Core") + 16 * g("G2 Instance Ram")
print(f"\ng2-standard-4 (1xL4, 4 vCPU, 16GB): spot {spot:.4f} USD/h, on-demand {ond:.4f} USD/h")
