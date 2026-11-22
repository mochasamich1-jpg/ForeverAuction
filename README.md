# Forever Auction

A free auction house addon for **WoW: Forever** (client 1.60.1). It scans the auction house and shows you deals in a window with tabs.

## Install

1. Download `ForeverAuction-x.y.z.zip` from the [latest release](../../releases/latest).
2. Unzip it into `World of Warcraft\_forever_\Interface\AddOns\` so you end up with `AddOns\ForeverAuction\ForeverAuction.toc`.
3. Restart the game.

## Tabs

| Tab | Shows |
|---|---|
| Vendor | Items listed below what a vendor pays for them, highest profit first |
| Quest | Items your quests need (needs [Questie](https://www.curseforge.com/wow/addons/questie)) |
| Disenchant | Gear that costs less than the enchanting mats it should give |
| Disenchant Log | Your own disenchants, so you can check the disenchant table against real results |
| Gear Upgrades | Prices for the upgrades GearQuest Forever suggests (optional) |

## Commands

| Command | What it does |
|---|---|
| `/fah` | Open the window |
| `/fah scan` | Scan the auction house (once per 15 minutes, the game's limit) |
| `/fah upgrades` | Recheck gear upgrades against the last scan |
| `/fah unhide` | Bring back items you hid on the Disenchant tab |

## Profession leveling calculator (optional)

`tools/professions/cheapest.py` reads your last scan (saved on `/reload` or logout) and works out the cheapest way to level the six crafting professions from 1 to 150:

```
python tools/professions/cheapest.py --out guide.md
```

Set `FOREVER_DIR` if WoW isn't in `C:\Program Files (x86)\World of Warcraft\_forever_`. The disenchant table and trainer costs are estimates and haven't all been checked on live servers.

## Tests

`cd tools && npm install && node run_smoke.js` runs the addon against a fake game client.
