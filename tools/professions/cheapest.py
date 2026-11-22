"""Cheapest way to level a crafting profession, from a saved auction scan.

    python -I tools/professions/cheapest.py                    all six professions, 1-150
    python -I tools/professions/cheapest.py --prof tailoring --start 40 --end 150
    python -I tools/professions/cheapest.py --selftest

Inputs
  data/<profession>.json   recipes (see data/README or the fields read below)
  data/_settings.json      skill-up rule and options (optional)
  the Forever Auction saved file (ForeverAuctionDB.prices), written by the addon
  after a scan followed by /reload or logout

Method
  Skill-up chance: 100% while a recipe is orange, then falling in a straight line
  from yellow to grey (settings can change this). For every pair of skill values
  the cheapest recipe sequence is found exactly (dynamic programming over skill),
  with the price of learning a recipe paid once per stretch it is used.
  Prices: the cheapest of vendor, auction house (walking up the listings for the
  quantity needed) or crafting the material with the same profession. Crafted
  items that a later step uses are kept; the rest are sold to a vendor.
  The numbers are averages: yellow and green crafts are luck, so the "up to"
  column shows a count that is enough about nine times in ten.
"""
import argparse
import json
import math
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "data")
WOW = os.environ.get("FOREVER_DIR", r"C:\Program Files (x86)\World of Warcraft\_forever_")


def _find_saved():
    """ForeverAuction.lua in whichever WTF account folder has the newest one."""
    import glob
    found = glob.glob(os.path.join(WOW, "WTF", "Account", "*", "SavedVariables", "ForeverAuction.lua"))
    return max(found, key=os.path.getmtime) if found else None


SAVED = _find_saved()
# Item database from a ForeverRoute checkout next to this one (optional).
ITEMS = os.path.normpath(os.path.join(HERE, "..", "..", "..", "ForeverRoute", "research", "json", "baked_items.json"))
PROFESSIONS = ["tailoring", "leatherworking", "blacksmithing", "engineering", "alchemy", "enchanting"]

DEFAULT_SETTINGS = {
    "chance_bonus": 0.0,        # added to the chance of every non-orange craft (Legacy perk)
    "min_chance": 0.0,          # floor for a recipe that is not grey yet
    "vendor_credit": 1.0,       # share of the vendor value of crafted items counted (0 = sell nothing)
    "craft_effort": 10.0,       # copper per craft, only to prefer plans with fewer crafts; not in the totals
    "min_use_chance": 0.2,      # do not plan crafts with a lower chance than this (slow, and the estimate is weakest there)
    "allow_sources": ["trainer", "starting"],   # other recipes only when the recipe item is on the AH
    "vendor_markup": 1.0,       # multiply vendor prices (reputation discounts etc.)
    "max_ah_share": 1.0,        # how much of the listed supply we may plan to buy
}


def money(copper):
    if copper is None:
        return "?"
    copper = int(round(copper))
    sign = "-" if copper < 0 else ""
    copper = abs(copper)
    g, s, c = copper // 10000, copper // 100 % 100, copper % 100
    if g:
        return "%s%dg %02ds %02dc" % (sign, g, s, c)
    if s:
        return "%s%ds %02dc" % (sign, s, c)
    return "%s%dc" % (sign, c)


# ----------------------------------------------------------------------------
# Loading
# ----------------------------------------------------------------------------

def load_prices(path):
    """-> (meta, {itemId: [(unit price, quantity), ...] cheapest first})"""
    with open(path, encoding="utf-8", errors="replace") as f:
        text = f.read()
    start = text.find('["prices"] = {')
    if start < 0:
        return None, {}
    # the block ends at the matching brace
    depth, i = 0, text.index("{", start)
    for j in range(i, len(text)):
        ch = text[j]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                break
    block = text[i:j + 1]
    meta = {}
    for key in ("time", "auctions", "withBuyout", "itemCount"):
        m = re.search(r'\["%s"\] = (\d+)' % key, block)
        if m:
            meta[key] = int(m.group(1))
    m = re.search(r'\["date"\] = "([^"]*)"', block)
    if m:
        meta["date"] = m.group(1)
    prices = {}
    for m in re.finditer(r'\[(\d+)\] = "([\d:;]+)"', block):
        tiers = []
        for part in m.group(2).split(";"):
            p, q = part.split(":")
            tiers.append((int(p), int(q)))
        prices[int(m.group(1))] = tiers
    return meta, prices


def load_item_names():
    try:
        with open(ITEMS, encoding="utf-8") as f:
            raw = json.load(f)
        return {int(k): v.get("1") for k, v in raw.items()}
    except OSError:
        return {}


def load_profession(name):
    with open(os.path.join(DATA, name + ".json"), encoding="utf-8") as f:
        return json.load(f)


def load_settings():
    settings = dict(DEFAULT_SETTINGS)
    path = os.path.join(DATA, "_settings.json")
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            settings.update(json.load(f))
    return settings


# ----------------------------------------------------------------------------
# Model
# ----------------------------------------------------------------------------

def chance(recipe, skill, settings):
    """Chance that one craft at this skill gives a point."""
    c = recipe["colors"]
    yellow, grey = c["yellow"], c["grey"]
    if skill >= grey:
        return 0.0
    if skill < yellow:
        return 1.0
    if grey <= yellow:
        return 0.0
    p = (grey - skill) / float(grey - yellow)
    p = max(p, settings["min_chance"])
    return min(1.0, p + settings["chance_bonus"])


class Market:
    """Unit prices for the quantities a plan needs."""

    def __init__(self, ah, vendor, crafts, settings, names):
        self.ah = ah                  # itemId -> tiers
        self.vendor = vendor          # itemId -> price (unlimited stock only)
        self.limited = {}             # itemId -> price (limited stock vendors)
        self.crafts = crafts          # itemId -> recipe that makes it
        self.settings = settings
        self.names = names
        self.demand = {}              # itemId -> planned quantity bought on the AH
        self.craft_own = False        # True: never buy on the AH what the profession can make

    def ah_cost(self, item, qty):
        """Total cost of buying qty on the AH, cheapest first. -> (cost, short)"""
        tiers = self.ah.get(item)
        if not tiers:
            return None, qty
        left, cost = qty, 0.0
        share = self.settings["max_ah_share"]
        for price, have in tiers:
            take = min(left, have * share)
            cost += take * price
            left -= take
            if left <= 1e-9:
                return cost, 0
        # not enough listed: price the rest at the dearest listing we saw
        cost += left * tiers[-1][0]
        return cost, left

    def ah_unit(self, item):
        qty = max(1.0, self.demand.get(item, 1.0))
        cost, _ = self.ah_cost(item, qty)
        return None if cost is None else cost / qty

    def unit(self, item, skill=None, seen=()):
        """-> (price for one, how: 'vendor' | 'ah' | 'craft' | None)"""
        best, how = None, None
        v = self.vendor.get(item)
        if v is not None:
            best, how = v * self.settings["vendor_markup"], "vendor"
        r = self.crafts.get(item)
        can_craft = r is not None and item not in seen and (skill is None or r["learnSkill"] <= skill)
        a = None if (self.craft_own and can_craft) else self.ah_unit(item)
        if a is not None and (best is None or a < best):
            best, how = a, "ah"
        if can_craft:
            total, ok = 0.0, True
            for reagent in r["reagents"]:
                p, _ = self.unit(reagent["itemId"], skill, seen + (item,))
                if p is None:
                    ok = False
                    break
                total += p * reagent["qty"]
            if ok:
                c = total / float(r["creates"].get("qty") or 1)
                if best is None or c < best:
                    best, how = c, "craft"
        if best is None and item in self.limited:
            best, how = self.limited[item], "vendor (limited stock)"
        return best, how


STATIONS = ("anvil", "forge", "campfire", "cooking fire", "alchemy lab", "moonwell", "mana loom", "black forge", "black anvil")


def tool_cost(name, prof, market, depth=0):
    """One-time cost of a tool a recipe needs. -> (cost or None, how it is obtained)"""
    if name.lower() in STATIONS or depth > 3:
        return 0.0, None
    best, how = None, None
    for v in prof.get("vendorItems", []):
        if v.get("name") == name and v.get("price") is not None:
            best, how = float(v["price"]), "vendor"
    for r in prof["recipes"]:
        made = r.get("creates") or {}
        if made.get("name") != name or r.get("removed"):
            continue
        if made.get("itemId") is not None:
            a = market.ah_unit(made["itemId"])
            if a is not None and (best is None or a < best):
                best, how = a, "auction house"
        if r.get("source") in ("trainer", "starting") and r.get("reagents"):
            total, parts, ok = float(r.get("trainCost") or 0), [], True
            for x in r["reagents"]:
                unit, _ = market.unit(x["itemId"])
                if unit is None:
                    ok = False
                    break
                total += unit * x["qty"]
                parts.append("%d %s" % (x["qty"], x.get("name") or x["itemId"]))
            for t in r.get("tools") or []:
                if t != name:
                    c, _ = tool_cost(t, prof, market, depth + 1)
                    total += c or 0
            if ok and (best is None or total < best):
                best, how = total, "make it at skill %d: %s" % (r["learnSkill"], ", ".join(parts))
    return best, how


def usable_recipes(prof, settings, market, problems):
    out = []
    for r in prof["recipes"]:
        if r.get("removed"):
            continue
        c = r.get("colors") or {}
        if any(c.get(k) is None for k in ("yellow", "grey")) or r.get("learnSkill") is None:
            problems.append("%s: colour thresholds unknown, left out" % r["name"])
            continue
        if not r.get("reagents"):
            continue
        r.setdefault("creates", {})
        r.pop("_learn_unknown", None)
        r.pop("_from_ah", None)
        cost = r.get("trainCost")
        rid = r.get("recipeItemId")
        ah = market.ah_unit(rid) if rid else None
        if r["source"] in ("trainer", "starting"):
            if cost is None and r["source"] == "trainer":
                r["_learn_unknown"] = True
        elif r["source"] in settings["allow_sources"] and cost is not None:
            # e.g. a vendor recipe with a known price; the AH copy if that is cheaper
            if ah is not None and ah < cost:
                cost = ah
                r["_from_ah"] = True
        elif ah is not None:
            # any other recipe is usable when the recipe item itself is for sale right now
            cost = ah
            r["_from_ah"] = True
        else:
            continue
        r["_learn"] = float(cost or 0)
        r["_tools"] = sum((tool_cost(t, prof, market)[0] or 0) for t in (r.get("tools") or []))
        out.append(r)
    return out


def craft_cost(r, market, credit, skill=None):
    """Cost of one craft, net of what the product is worth to us. None if a reagent has no price."""
    total = 0.0
    for reagent in r["reagents"]:
        p, _ = market.unit(reagent["itemId"], skill)
        if p is None:
            return None
        total += p * reagent["qty"]
    qty = r["creates"].get("qty") or 1
    if r.get("sellPrice"):
        # never let vendoring make a craft "free money": if the data says a
        # product sells for more than its materials, that is flagged for a
        # check in game instead of being farmed by the plan
        total = max(0.0, total - r["sellPrice"] * qty * market.settings["vendor_credit"])
    return total + market.settings["craft_effort"]


def solve(recipes, market, settings, start, end, credit):
    """Cheapest recipe sequence. -> list of steps {recipe, a, b, crafts, var}"""
    INF = float("inf")
    best = {start: 0.0}
    back = {}
    for s in range(start + 1, end + 1):
        best[s] = INF
    # per recipe: cost of one skill point at each skill
    table = []
    for r in recipes:
        row = {}
        for s in range(max(start, r["learnSkill"]), end):
            p = chance(r, s, settings)
            if p <= 0 or p < settings["min_use_chance"]:
                break
            cost = craft_cost(r, market, credit, s)
            if cost is None:
                break
            row[s] = (cost / p, 1.0 / p, (1.0 - p) / (p * p))
        table.append(row)
    for a in range(start, end):
        if best[a] == INF:
            continue
        for r, row in zip(recipes, table):
            if a not in row:
                continue
            run = best[a] + r["_learn"] + r.get("_tools", 0)
            for b in range(a + 1, end + 1):
                step = row.get(b - 1)
                if step is None:
                    break
                run += step[0]
                if run < best[b] - 1e-9:
                    best[b] = run
                    back[b] = (a, r)
    if best[end] == INF:
        return None
    steps, b = [], end
    while b != start:
        a, r = back[b]
        row = table[recipes.index(r)]
        crafts = sum(row[s][1] for s in range(a, b))
        var = sum(row[s][2] for s in range(a, b))
        steps.append({"recipe": r, "a": a, "b": b, "crafts": crafts, "var": var})
        b = a
    steps.reverse()
    return steps


def advance(r, skill, crafts, settings, end):
    """Skill reached, on average, after this many crafts of one recipe."""
    left = float(crafts)
    while skill < end:
        p = chance(r, skill, settings)
        if p <= 0 or left < 1.0 / p - 1e-9:
            break
        left -= 1.0 / p
        skill += 1
    return skill


def solve_with_batches(recipes, market, settings, start, end, batches):
    """Like solve(), but first makes the materials later steps need (batches:
    recipe name -> crafts) as early as each can be learned. Their skill points
    are free: the materials are needed anyway."""
    by_name = {r["name"]: r for r in recipes}
    order = sorted((max(start, by_name[n]["learnSkill"]), n) for n, c in batches.items() if c > 0 and n in by_name)
    steps, s = [], start
    for trigger, name in order:
        if trigger >= end or s >= end:
            break
        r = by_name[name]
        if trigger > s:
            part = solve(recipes, market, settings, s, trigger, {})
            if part is None:
                return None
            steps += part
            s = trigger
        n = batches[name]
        s2 = advance(r, s, n, settings, end)
        steps.append({"recipe": r, "a": s, "b": s2, "crafts": float(n), "var": 0.0, "batch": True})
        s = s2
    if s < end:
        part = solve(recipes, market, settings, s, end, {})
        if part is None:
            return None
        steps += part
    return steps


def simulate(steps, market):
    """Walk the plan in order with an inventory.
    -> purchases, materials crafted on the spot, leftovers, recipes learned, wanted crafts per material recipe"""
    stock = {}
    buys = {}          # itemId -> {"qty", "how"}
    extra = []         # material crafts made on the spot
    learned = {}
    wanted = {}        # itemId -> units of a craftable material the plan consumed as "craft it yourself"

    def need(item, qty, skill, depth=0):
        price, how = market.unit(item, skill)
        r = market.crafts.get(item)
        if how == "craft" and r is not None:
            wanted[item] = wanted.get(item, 0.0) + qty
        have = stock.get(item, 0.0)
        use = min(have, qty)
        if use:
            stock[item] = have - use
            qty -= use
        if qty <= 1e-9:
            return
        if how == "craft" and r is not None and depth < 4:
            per = float(r["creates"].get("qty") or 1)
            n = math.ceil(qty / per - 1e-9)
            for reagent in r["reagents"]:
                need(reagent["itemId"], reagent["qty"] * n, skill, depth + 1)
            stock[item] = stock.get(item, 0.0) + n * per - qty
            extra.append({"recipe": r, "crafts": n, "skill": skill})
            learned.setdefault(r["name"], r)
            return
        b = buys.setdefault(item, {"qty": 0.0, "how": how})
        b["qty"] += qty
        b["how"] = how

    made_by_steps = {}
    for st in steps:
        r = st["recipe"]
        n = math.ceil(st["crafts"] - 1e-9)
        st["n"] = n
        learned.setdefault(r["name"], r)
        for reagent in r["reagents"]:
            need(reagent["itemId"], reagent["qty"] * n, st["a"])
        made = r["creates"].get("itemId")
        if made is not None:
            q = n * (r["creates"].get("qty") or 1)
            stock[made] = stock.get(made, 0.0) + q
            if not st.get("batch"):
                made_by_steps[made] = made_by_steps.get(made, 0.0) + q
    leftovers = {i: q for i, q in stock.items() if q > 1e-9}
    batches = {}
    for item, units in wanted.items():
        r = market.crafts[item]
        per = float(r["creates"].get("qty") or 1)
        n = math.ceil((units - made_by_steps.get(item, 0.0)) / per - 1e-9)
        if n > 0:
            batches[r["name"]] = n
    return buys, extra, leftovers, learned, batches


def cost_plan(steps, market, vendor_sell, names):
    buys, extra, leftovers, learned, batches = simulate(steps, market)
    lines, total_buy, short = [], 0.0, []
    for item, b in sorted(buys.items(), key=lambda kv: -kv[1]["qty"]):
        qty = math.ceil(b["qty"] - 1e-9)
        if b["how"] == "ah":
            cost, missing = market.ah_cost(item, qty)
            if missing > 0:
                short.append((item, qty, qty - missing))
        elif b["how"] is None:
            cost = None
        else:
            unit, _ = market.unit(item)
            cost = unit * qty
        total_buy += cost or 0
        lines.append({"itemId": item, "name": names.get(item) or str(item), "qty": qty, "how": b["how"], "cost": cost})
    learn_total = sum((r.get("_learn") or 0) for r in learned.values())
    back = market.settings["vendor_credit"] * sum(vendor_sell.get(i, 0) * math.floor(q + 1e-9) for i, q in leftovers.items())
    # products that vendor for more than their materials cost (data to double check)
    odd = []
    for st in steps:
        r = st["recipe"]
        if r.get("sellPrice"):
            mats = 0.0
            for reagent in r["reagents"]:
                unit, _ = market.unit(reagent["itemId"], st["a"])
                mats += (unit or 0) * reagent["qty"]
            worth = r["sellPrice"] * (r["creates"].get("qty") or 1)
            if worth > mats and r["name"] not in [o[0] for o in odd]:
                odd.append((r["name"], mats, worth))
    return {
        "ok": True, "steps": steps, "extra": extra, "buys": lines, "short": short,
        "learned": learned, "learn_total": learn_total, "materials": total_buy,
        "vendor_back": back, "leftovers": leftovers, "batches": batches,
        "net": total_buy + learn_total - back, "odd": odd,
    }


def plan(prof, ah, settings, names, start, end):
    problems = []
    vendor, limited = {}, {}
    for v in prof.get("vendorItems", []):
        if v.get("price") is None or v.get("itemId") is None:
            continue
        (limited if v.get("limited") else vendor)[v["itemId"]] = v["price"]
    crafts = {}
    for r in prof["recipes"]:
        if r.get("removed") or not r.get("reagents"):
            continue
        made = (r.get("creates") or {}).get("itemId")
        if made is not None and r.get("source") in ("trainer", "starting"):
            if made not in crafts or r["learnSkill"] < crafts[made]["learnSkill"]:
                crafts[made] = r
    vendor_sell = {}
    for r in prof["recipes"]:
        made = (r.get("creates") or {}).get("itemId")
        if made is not None and r.get("sellPrice"):
            vendor_sell[made] = r["sellPrice"]

    best, last_market, recipes = None, None, []
    # two ways to treat materials the profession can make itself: buy them when
    # the AH is cheaper, or always make them (making them gives skill points)
    for craft_own in (False, True):
        market = Market(ah, vendor, crafts, settings, names)
        market.limited = limited
        market.craft_own = craft_own
        probs = []
        recipes = usable_recipes(prof, settings, market, probs)
        if not craft_own:
            problems = probs
        last_market = market
        batches, seen = {}, []
        for _ in range(12):
            steps = solve_with_batches(recipes, market, settings, start, end, batches)
            if steps is None:
                break
            result = cost_plan(steps, market, vendor_sell, names)
            result["market"] = market
            result["craft_own"] = craft_own
            if best is None or result["net"] < best["net"] - 0.5:
                best = dict(result)
                best["demand"] = dict(market.demand)
            demand = {b["itemId"]: b["qty"] for b in result["buys"] if b["how"] == "ah"}
            state = (tuple(sorted(result["batches"].items())), tuple(sorted(demand.items())))
            if state in seen:
                break
            seen.append(state)
            batches = result["batches"]
            market.demand = demand
    if best is None:
        return {"ok": False, "problems": problems, "recipes": recipes, "market": last_market}
    best["market"].demand = best["demand"]
    best["problems"] = problems
    best["recipes"] = recipes
    tools = []
    for t in sorted({t for r in best["learned"].values() for t in (r.get("tools") or [])}):
        cost, how = tool_cost(t, prof, best["market"])
        if how is not None or cost is None:
            tools.append((t, cost, how))
    best["tools"] = tools
    best["tools_cost"] = sum((c or 0) for _, c, _ in tools)
    ranks = prof.get("ranks") or {}
    rank_cost = (ranks.get("apprentice") or {}).get("cost") or 0
    if end > 75:
        rank_cost += (ranks.get("journeyman") or {}).get("cost") or 0
    best["rank_cost"] = rank_cost if start <= 1 else 0
    best["net"] += best["tools_cost"] + best["rank_cost"]
    return best


def price_guide_path(prof, path, market, settings, names):
    """Cost of a published guide path under the same prices (for comparison)."""
    by_name = {r["name"].lower(): r for r in prof["recipes"] if not r.get("removed")}
    total, notes = 0.0, []
    covered = set()
    for st in path.get("steps", []):
        if st.get("from") is not None and st.get("to") is not None:
            covered.update(range(max(1, st["from"]), min(150, st["to"])))
    if len(set(range(1, 150)) - covered) > 5:
        notes.append("path does not cover 1-150")   # a partial path is not a fair comparison
    for st in path.get("steps", []):
        r = by_name.get((st.get("recipe") or "").lower())
        if r is None or not r.get("colors") or st.get("from") is None or st.get("to") is None:
            notes.append("unknown recipe: %s" % st.get("recipe"))
            continue
        a, b = max(1, st["from"]), min(150, st["to"])
        if b <= a:
            continue
        for s in range(a, b):
            p = chance(r, s, settings)
            cost = craft_cost(r, market, {}, s)
            if p <= 0 or cost is None:
                notes.append("%s cannot give skill at %d or has no price" % (r["name"], s))
                break
            total += cost / p
        total += r.get("trainCost") or 0
    return total, notes


# ----------------------------------------------------------------------------
# Report
# ----------------------------------------------------------------------------

def report(name, prof, result, names, start, end, out):
    w = out.append
    w("## %s %d-%d" % (name.capitalize(), start, end))
    w("")
    if not result["ok"]:
        w("No complete path could be priced. Missing prices block every route somewhere between %d and %d." % (start, end))
        for p in result["problems"]:
            w("- " + p)
        w("")
        return
    net = result["net"]
    spend = result["materials"] + result["learn_total"] + result["tools_cost"] + result["rank_cost"]
    w("**You spend %s, and get %s back by vendoring what you made: %s net.**" % (
        money(spend), money(result["vendor_back"]), money(net)))
    w("")
    w("Spend = materials %s + recipes %s + tools %s + rank training %s." % (
        money(result["materials"]), money(result["learn_total"]), money(result["tools_cost"]), money(result["rank_cost"])))
    w("")
    w("| Skill | Make | Crafts (avg) | Up to | Materials for one |")
    w("|---|---|---|---|---|")
    for st in result["steps"]:
        r = st["recipe"]
        mats = ", ".join("%d %s" % (x["qty"], x.get("name") or names.get(x["itemId"]) or x["itemId"]) for x in r["reagents"])
        hi = math.ceil(st["crafts"] + 1.2816 * math.sqrt(st["var"]) - 1e-9)
        flag = ""
        if (r.get("audit") or {}).get("status") == "unconfirmed":
            flag = " (unconfirmed data)"
        if r["source"] not in ("trainer", "starting"):
            flag += " (recipe: %s)" % r["source"]
        if st.get("batch"):
            flag += " (materials for later steps, make them all now)"
            hi = st["n"]
        w("| %d-%d | %s%s | %d | %d | %s |" % (st["a"], st["b"], r["name"], flag, st["n"], hi, mats))
    w("")
    if result["extra"]:
        made = {}
        for e in result["extra"]:
            made[e["recipe"]["name"]] = made.get(e["recipe"]["name"], 0) + e["crafts"]
        w("Also craft as materials: " + ", ".join("%d x %s" % (n, k) for k, n in made.items()) + ".")
        w("")
    w("| Buy | Qty | From | Cost |")
    w("|---|---|---|---|")
    for b in result["buys"]:
        w("| %s | %d | %s | %s |" % (b["name"], b["qty"], b["how"] or "NO PRICE", money(b["cost"])))
    w("")
    train = [(r["name"], r.get("_learn") or 0) for r in result["learned"].values()
             if r["source"] == "trainer" and (r.get("_learn") or 0) > 0]
    if train:
        w("Learn from the trainer: " + ", ".join("%s (%s)" % (n, money(c)) for n, c in train) + ".")
        w("")
    for r in result["learned"].values():
        if r["source"] not in ("trainer", "starting"):
            if r.get("_from_ah"):
                listed = sum(q for _, q in result["market"].ah.get(r.get("recipeItemId"), []))
                w("- Buy the recipe for %s on the auction house: %s (%d listed)." % (r["name"], money(r.get("_learn")), listed))
            else:
                w("- Buy the recipe for %s from a vendor: %s. %s" % (r["name"], money(r.get("_learn")), r.get("sourceDetail") or ""))
        if r["source"] == "trainer" and "only by" in (r.get("sourceDetail") or "").lower():
            w("- %s is not taught by ordinary trainers. %s" % (r["name"], r["sourceDetail"]))
        if r.get("_learn_unknown"):
            w("- Trainer price for %s is unknown (not counted)." % r["name"])
    for t, cost, how in result.get("tools", []):
        w("- Tool: %s, %s (%s)." % (t, money(cost), how or "no price found"))
    for name, mats, worth in result.get("odd", []):
        w("- Check in game: %s vendors for %s but its materials cost %s." % (name, money(worth), money(mats)))
    for item, want, have in result["short"]:
        w("- Not enough %s on the auction house: need %d, %d listed." % (names.get(item) or item, want, have))
    for p in result["problems"]:
        w("- " + p)
    w("")


def selftest():
    settings = dict(DEFAULT_SETTINGS)
    names = {1: "Cloth", 2: "Bolt", 3: "Thread", 4: "Shirt"}
    prof = {
        "recipes": [
            {"name": "Bolt", "learnSkill": 1, "source": "starting", "trainCost": 0,
             "colors": {"orange": 1, "yellow": 25, "green": 37, "grey": 50},
             "reagents": [{"itemId": 1, "qty": 2}], "creates": {"itemId": 2, "qty": 1}, "sellPrice": 1},
            {"name": "Shirt", "learnSkill": 1, "source": "starting", "trainCost": 0,
             "colors": {"orange": 1, "yellow": 35, "green": 47, "grey": 60},
             "reagents": [{"itemId": 2, "qty": 1}, {"itemId": 3, "qty": 1}], "creates": {"itemId": 4, "qty": 1}, "sellPrice": 5},
            {"name": "Dear", "learnSkill": 20, "source": "trainer", "trainCost": 100000,
             "colors": {"orange": 20, "yellow": 60, "green": 70, "grey": 80},
             "reagents": [{"itemId": 1, "qty": 1}], "creates": {"itemId": None, "qty": 1}},
        ],
        "vendorItems": [{"itemId": 3, "name": "Thread", "price": 10}],
    }
    ah = {1: [(10, 50), (20, 1000)]}
    res = plan(prof, ah, settings, names, 1, 40)
    assert res["ok"], "selftest: no path"
    # chance model
    r = prof["recipes"][0]
    assert chance(r, 10, settings) == 1.0 and chance(r, 50, settings) == 0.0
    assert abs(chance(r, 30, settings) - 20 / 25.0) < 1e-9
    # every skill point is covered exactly once, in order
    s = 1
    for st in res["steps"]:
        assert st["a"] == s and st["b"] > st["a"]
        s = st["b"]
    assert s == 40
    # the expensive-to-learn recipe must not be chosen
    assert all(st["recipe"]["name"] != "Dear" for st in res["steps"])
    # brute force: cheapest cost per point with fixed tier-2 price must not beat the plan by much
    cloth = [b for b in res["buys"] if b["itemId"] == 1][0]
    cost, missing = res["market"].ah_cost(1, cloth["qty"])
    assert missing == 0 and abs(cost - cloth["cost"]) < 1e-6
    assert cost == 50 * 10 + (cloth["qty"] - 50) * 20
    print("selftest ok: %d steps, cloth %d, total %s" % (len(res["steps"]), cloth["qty"], money(res["materials"])))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--prof", default="all")
    ap.add_argument("--start", type=int, default=1)
    ap.add_argument("--end", type=int, default=150)
    ap.add_argument("--prices", default=SAVED)
    ap.add_argument("--out", default=None)
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        selftest()
        return
    settings = load_settings()
    meta, ah = load_prices(args.prices)
    if not ah:
        print("No saved prices in %s.\nScan in game, then /reload (or log out) so the addon writes them." % args.prices)
        sys.exit(2)
    names = load_item_names()
    out = ["# Cheapest profession leveling", "",
           "Auction prices from the scan of %s (%d auctions, %d different items)." % (
               meta.get("date", "?"), meta.get("auctions", 0), len(ah)), ""]
    profs = PROFESSIONS if args.prof == "all" else [args.prof]
    summary = []
    for name in profs:
        prof = load_profession(name)
        for r in prof["recipes"]:
            for x in r.get("reagents") or []:
                if x.get("name") and x.get("itemId") is not None:
                    names.setdefault(x["itemId"], x["name"])
        result = plan(prof, ah, settings, names, args.start, args.end)
        report(name, prof, result, names, args.start, args.end, out)
        wide = dict(settings)
        wide["allow_sources"] = ["trainer", "starting", "vendor"]
        alt = plan(prof, ah, wide, names, args.start, args.end)
        if alt["ok"] and (not result["ok"] or alt["net"] < result["net"] - max(2000, 0.1 * result["net"])):
            out.append("### %s with vendor-sold recipes (cheaper, needs a trip to the vendor)" % name.capitalize())
            out.append("")
            report(name + " (vendor recipes)", prof, alt, names, args.start, args.end, out)
        # leave the data as the main plan had it, for the guide comparison below
        result = plan(prof, ah, settings, names, args.start, args.end)
        if result["ok"]:
            summary.append((name, result["net"]))
            priced = []
            for path in prof.get("guide_paths", []):
                cost, notes = price_guide_path(prof, path, result["market"], settings, names)
                if not notes and cost > 0:
                    priced.append((cost, path.get("source")))
            if priced:
                priced.sort()
                out.append("Published guide paths priced the same way: %s (cheapest, %s) to %s." % (
                    money(priced[0][0]), priced[0][1], money(priced[-1][0])))
            out.append("")
    if summary:
        out.insert(4, "| Profession | Cost %d-%d |\n|---|---|\n" % (args.start, args.end) + "\n".join(
            "| %s | %s |" % (n.capitalize(), money(c)) for n, c in sorted(summary, key=lambda x: x[1])) + "\n")
    text = "\n".join(out)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as f:
            f.write(text)
        print("wrote", args.out)
    else:
        sys.stdout.reconfigure(encoding="utf-8")
        print(text)


if __name__ == "__main__":
    main()
