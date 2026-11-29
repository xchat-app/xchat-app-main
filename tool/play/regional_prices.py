#!/usr/bin/env python3
"""Lower subscription prices where incomes are lower (2026-11-29).

Every region used to pay roughly the US price. Most people tapping "buy" now
are in India, Pakistan, Egypt, Nigeria, Iraq, Lebanon, Yemen..., where a
$59.99 year is a large share of a monthly wage. This sets, for every base plan
of the six subscriptions (loc1/loc2 x level1/2/3):

  low and lower-middle income (World Bank)  30% of the US price
  upper-middle income                       50% of the US price
  high income, or not in the list           unchanged

The reduced US-dollar amount is turned into each region's own currency by
Play's convertRegionPrices, the same conversion the Console uses, so prices
follow local conventions. Income groups are the World Bank's
(api.worldbank.org/v2/country), saved in income_groups.json.

Only new purchases are affected: existing subscribers keep what they pay
(no price migration). `yearly` and `yearly-trial` get identical prices.

  PLAY_SERVICE_ACCOUNT_JSON_PATH=... python3 tool/play/regional_prices.py           # dry run
  PLAY_SERVICE_ACCOUNT_JSON_PATH=... python3 tool/play/regional_prices.py --apply   # write
  ... --restore <snapshot.json>   # put back the regionalConfigs of a saved snapshot
"""

import argparse
import copy
import json
import math
import os
import sys
import urllib.parse

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import play_publish as p  # noqa: E402

PACKAGE = "com.oxchat.lite"
PRODUCTS = [f"loc{l}.level{t}" for l in (1, 2) for t in (1, 2, 3)]
REGIONS_VERSION = "2026/01"  # older versions reject ARS prices
FACTOR = {"LIC": 0.3, "LMC": 0.3, "UMC": 0.5}
HERE = os.path.dirname(os.path.abspath(__file__))


def money(m):
    return int(m.get("units", "0")) + m.get("nanos", 0) / 1e9


def usd(amount):
    units = int(amount)
    return {"currencyCode": "USD", "units": str(units), "nanos": int(round((amount - units) * 100)) * 10_000_000}


def nice_usd(x):
    """17.997 -> 17.99, 2.995 -> 2.99, 0.597 -> 0.59"""
    if x < 1.5:
        return math.floor(x * 10) / 10 + 0.09
    return round(x) - 0.01


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--restore", metavar="SNAPSHOT")
    ap.add_argument("--snapshot", default=os.path.expanduser(
        "~/Documents/xchat-metrics/subscription-prices-before-2026-11-29.json"))
    args = ap.parse_args()
    token = p.access_token(p.load_service_account())
    rv = urllib.parse.quote(REGIONS_VERSION, safe="")
    base = f"{p.API}/applications/{PACKAGE}"
    income = json.load(open(os.path.join(HERE, "income_groups.json")))

    subs = {pid: p.call(token, f"{base}/subscriptions/{pid}") for pid in PRODUCTS}
    if args.apply and not os.path.exists(args.snapshot):
        os.makedirs(os.path.dirname(args.snapshot), exist_ok=True)
        json.dump(subs, open(args.snapshot, "w"), indent=1)
        print(f"snapshot: {args.snapshot}", file=sys.stderr)

    restore = json.load(open(args.restore)) if args.restore else None
    converted = {}

    def convert(amount):
        if amount not in converted:
            r = p.call(token, f"{base}/pricing:convertRegionPrices", "POST", body={"price": usd(amount)})
            converted[amount] = {k: v["price"] for k, v in r["convertedRegionPrices"].items()}
        return converted[amount]

    for pid in PRODUCTS:
        body = copy.deepcopy(subs[pid])
        changed = 0
        for bp in body["basePlans"]:
            n = 0
            if restore:
                old = {b["basePlanId"]: b for b in restore[pid]["basePlans"]}.get(bp["basePlanId"])
                if old:
                    bp["regionalConfigs"] = old["regionalConfigs"]
                    changed += 1
                continue
            us = next(rc for rc in bp["regionalConfigs"] if rc["regionCode"] == "US")["price"]
            assert us["currencyCode"] == "USD"
            line = []
            for rc in bp["regionalConfigs"]:
                f = FACTOR.get(income.get(rc["regionCode"]))
                if not f:
                    continue
                target = nice_usd(money(us) * f)
                new = convert(target).get(rc["regionCode"])
                if not new or new["currencyCode"] != rc["price"]["currencyCode"]:
                    print(f"  ! {pid}/{bp['basePlanId']} {rc['regionCode']}: no conversion, kept", file=sys.stderr)
                    continue
                if rc["regionCode"] in ("IN", "PK", "EG", "IQ", "LB", "BR", "ID"):
                    line.append(f"{rc['regionCode']} {money(rc['price']):g}->{money(new):g}")
                rc["price"] = new
                n += 1
            changed += n
            print(f"{pid}/{bp['basePlanId']} (US {money(us):g}): {n} regions; " + ", ".join(line), file=sys.stderr)
        if args.apply or restore:
            p.call(token, f"{base}/subscriptions/{pid}?updateMask=basePlans&regionsVersion.version={rv}",
                   "PATCH", body=body)
            print(f"  written {pid}", file=sys.stderr)


if __name__ == "__main__":
    main()
