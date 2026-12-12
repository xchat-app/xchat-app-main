#!/usr/bin/env python3
"""Set up the 7-day free trial on Google Play (yearly: release 53; monthly: 62).

For each of the six subscriptions (loc1/loc2 x level1/2/3) this adds:

  base plan  yearly-trial   a copy of `yearly`: same price in every region,
                            same billing period, not legacy-compatible
  offer      free-7d        on yearly-trial: one free 7-day phase, only for
                            people who never had any XChat subscription

and with `--base monthly` the same for `monthly` (`monthly-trial`), which
62 starts instead: a year's price charged when the trial ended was mostly
declined. Builds 53–61 only know `yearly-trial`; they pick `monthly`/`yearly`
by exact base plan id, so `monthly-trial` is invisible to them.

Why a second base plan instead of an offer on `yearly`: the billing plugin
turns every offer into its own ProductDetails priced by its first phase, and
builds up to 52 take the *last* `yearly` entry for the price they show and the
*first* for what they buy. An offer on `yearly` would make those builds show
"Free" and possibly charge at once. They only match the base plan id
`yearly` exactly, so `yearly-trial` is invisible to them; 53 picks it when Play
returns the free offer (i.e. the user is eligible) and falls back to `yearly`.

Prices on a trial base plan must follow its plan: a price change to one needs
the same change to the other.

  PLAY_SERVICE_ACCOUNT_JSON_PATH=... python3 tool/play/create_trial.py            # show what would change
  PLAY_SERVICE_ACCOUNT_JSON_PATH=... python3 tool/play/create_trial.py --apply    # create, still inactive
  PLAY_SERVICE_ACCOUNT_JSON_PATH=... python3 tool/play/create_trial.py --activate # make them live
  PLAY_SERVICE_ACCOUNT_JSON_PATH=... python3 tool/play/create_trial.py --base monthly --deactivate-offer
                                                     # stop selling the trial (base plan stays)

Trials ended: yearly-trial free-7d deactivated 2026-12-07 (none of the first
nine converted), monthly-trial free-7d on 2026-12-12 (trial starts kept
falling and 19 of 21 monthly trials never opened the app again); since then
only direct monthly and yearly purchases. Deactivating the offer stops new
trials only: subscriptions already in a trial still end in a charge. Builds
53+ show the trial only when Play returns the offer, so no release is needed.

Activate only after the relay accepts trial purchases (payment_state 2) —
before that a trial would fail verification and Play would cancel it.
"""

import argparse
import copy
import os
import sys
import urllib.parse

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import play_publish as p  # noqa: E402

PACKAGE = "com.oxchat.lite"
PRODUCTS = [f"loc{l}.level{t}" for l in (1, 2) for t in (1, 2, 3)]
BASE = "yearly"  # --base
TRIAL_BASE = "yearly-trial"
OFFER = "free-7d"
REGIONS_VERSION = "2026/01"  # older versions reject ARS prices


def subscription(token, pid):
    return p.call(token, f"{p.API}/applications/{PACKAGE}/subscriptions/{pid}")


def trial_base_plan(yearly):
    bp = {
        "basePlanId": TRIAL_BASE,
        "regionalConfigs": copy.deepcopy(yearly["regionalConfigs"]),
        "autoRenewingBasePlanType": dict(yearly["autoRenewingBasePlanType"], legacyCompatible=False),
        "offerTags": [{"tag": "trial"}],
    }
    bp["autoRenewingBasePlanType"].pop("legacyCompatibleSubscriptionOfferId", None)
    if "otherRegionsConfig" in yearly:
        bp["otherRegionsConfig"] = copy.deepcopy(yearly["otherRegionsConfig"])
    return bp


def trial_offer(pid, regions):
    return {
        "packageName": PACKAGE,
        "productId": pid,
        "basePlanId": TRIAL_BASE,
        "offerId": OFFER,
        "phases": [{
            "recurrenceCount": 1,
            "duration": "P7D",
            "regionalConfigs": [{"regionCode": r, "free": {}} for r in regions],
            "otherRegionsConfig": {"free": {}},
        }],
        "targeting": {"acquisitionRule": {"scope": {"anySubscriptionInApp": {}}}},
        "regionalConfigs": [{"regionCode": r, "newSubscriberAvailability": True} for r in regions],
        "otherRegionsConfig": {"otherRegionsNewSubscriberAvailability": True},
        "offerTags": [{"tag": "trial"}],
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--apply", action="store_true", help="create the base plans and offers (inactive)")
    ap.add_argument("--activate", action="store_true", help="activate the base plans and offers")
    ap.add_argument("--deactivate-offer", action="store_true",
                    help="deactivate the free-7d offer (no new trials); the trial base plan stays active")
    ap.add_argument("--base", choices=["yearly", "monthly"], default="yearly")
    args = ap.parse_args()
    global BASE, TRIAL_BASE
    BASE, TRIAL_BASE = args.base, f"{args.base}-trial"
    token = p.access_token(p.load_service_account())
    rv = urllib.parse.quote(REGIONS_VERSION, safe="")

    for pid in PRODUCTS:
        sub = subscription(token, pid)
        plans = {bp["basePlanId"]: bp for bp in sub.get("basePlans", [])}
        yearly = plans[BASE]
        regions = [r["regionCode"] for r in yearly["regionalConfigs"]]
        have_plan = TRIAL_BASE in plans
        offers = p.call(token, f"{p.API}/applications/{PACKAGE}/subscriptions/{pid}/basePlans/-/offers")
        have_offer = any(o["basePlanId"] == TRIAL_BASE and o["offerId"] == OFFER
                         for o in offers.get("subscriptionOffers", []))
        print(f"{pid}: {len(regions)} regions; {TRIAL_BASE} {'exists (' + plans[TRIAL_BASE].get('state', '?') + ')' if have_plan else 'missing'}; "
              f"offer {OFFER} {'exists' if have_offer else 'missing'}", file=sys.stderr)

        if args.apply and not have_plan:
            body = copy.deepcopy(sub)
            body["basePlans"].append(trial_base_plan(yearly))
            p.call(token, f"{p.API}/applications/{PACKAGE}/subscriptions/{pid}"
                          f"?updateMask=basePlans&regionsVersion.version={rv}", "PATCH", body=body)
            print(f"  + base plan {TRIAL_BASE}", file=sys.stderr)
        if args.apply and not have_offer:
            p.call(token, f"{p.API}/applications/{PACKAGE}/subscriptions/{pid}/basePlans/{TRIAL_BASE}/offers"
                          f"?offerId={OFFER}&regionsVersion.version={rv}", "POST", body=trial_offer(pid, regions))
            print(f"  + offer {OFFER}", file=sys.stderr)
        if args.activate:
            p.call(token, f"{p.API}/applications/{PACKAGE}/subscriptions/{pid}/basePlans/{TRIAL_BASE}:activate",
                   "POST", body={"packageName": PACKAGE, "productId": pid, "basePlanId": TRIAL_BASE})
            p.call(token, f"{p.API}/applications/{PACKAGE}/subscriptions/{pid}/basePlans/{TRIAL_BASE}/offers/{OFFER}:activate",
                   "POST", body={"packageName": PACKAGE, "productId": pid, "basePlanId": TRIAL_BASE, "offerId": OFFER})
            print(f"  activated {TRIAL_BASE} and {OFFER}", file=sys.stderr)
        if args.deactivate_offer and have_offer:
            p.call(token, f"{p.API}/applications/{PACKAGE}/subscriptions/{pid}/basePlans/{TRIAL_BASE}/offers/{OFFER}:deactivate",
                   "POST", body={"packageName": PACKAGE, "productId": pid, "basePlanId": TRIAL_BASE, "offerId": OFFER})
            print(f"  deactivated {OFFER} on {TRIAL_BASE}", file=sys.stderr)


if __name__ == "__main__":
    main()
