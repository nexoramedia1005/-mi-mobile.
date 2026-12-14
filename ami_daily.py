
import json
import os
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from urllib.error import HTTPError, URLError
from zoneinfo import ZoneInfo

API_URL = "https://api.api.sh/avito/v1/search"
API_KEY = os.environ.get("AVITO_API_KEY")

if not API_KEY:
    print("ERROR: AVITO_API_KEY secret is missing.")
    sys.exit(1)

SEARCHES = [
    # Пустой q + категория telefony возвращает смартфоны всех брендов.
    {"key": "smartphones", "name": "Все смартфоны", "q": "",
     "category": "telefony"},
    {"key": "laptops", "name": "Ноутбуки", "q": "ноутбук",
     "category": "noutbuki"},
    {"key": "sneakers", "name": "Кроссовки", "q": "кроссовки",
     "category": "odezhda_obuv_aksessuary"},
    {"key": "winter_jackets", "name": "Зимние куртки",
     "q": "зимняя куртка",
     "category": "odezhda_obuv_aksessuary"},
    {"key": "tv", "name": "Телевизоры", "q": "телевизор",
     "category": "bytovaya_elektronika"}
]

ROTATING_NICHES = [
    {"key": "headphones", "name": "Наушники", "q": "наушники", "category": "bytovaya_elektronika"},
    {"key": "smartwatches", "name": "Умные часы", "q": "умные часы", "category": "bytovaya_elektronika"},
    {"key": "powerbanks", "name": "Power Bank", "q": "power bank", "category": "bytovaya_elektronika"},
    {"key": "speakers", "name": "Bluetooth-колонки", "q": "bluetooth колонка", "category": "bytovaya_elektronika"},
    {"key": "chargers", "name": "Зарядные устройства", "q": "зарядное устройство", "category": "bytovaya_elektronika"},
    {"key": "fitness_bands", "name": "Фитнес-браслеты", "q": "фитнес браслет", "category": "bytovaya_elektronika"},
    {"key": "gaming_accessories", "name": "Игровые аксессуары", "q": "игровая мышь клавиатура", "category": "bytovaya_elektronika"},
    {"key": "car_gadgets", "name": "Автогаджеты", "q": "автодержатель зарядка", "category": "bytovaya_elektronika"},
    {"key": "small_appliances", "name": "Мелкая бытовая техника", "q": "мелкая бытовая техника", "category": "bytovaya_elektronika"},
    {"key": "glasses", "name": "Очки", "q": "очки солнцезащитные", "category": "odezhda_obuv_aksessuary"}
]


def api_request(params):
    url = API_URL + "?" + urlencode(params)
    request = Request(
        url,
        headers={
            "x-api-key": API_KEY,
            "Accept": "application/json"
        }
    )

    delays = [30, 60, 120]

    for attempt in range(4):
        try:
            print(f"API attempt {attempt + 1}/4")

            with urlopen(request, timeout=120) as response:
                data = json.loads(
                    response.read().decode("utf-8")
                )

            if data.get("success") is False:
                raise RuntimeError(
                    data.get("error", "Unknown API error")
                )

            return data

        except HTTPError as error:
            detail = error.read().decode(
                "utf-8", errors="replace"
            )

            temporary = (
                error.code == 429 or error.code >= 500
                or "status 429" in detail
            )

            if not temporary or attempt == 3:
                raise RuntimeError(
                    f"HTTP {error.code}: {detail[:700]}"
                )

            print(
                f"Temporary HTTP {error.code}. "
                f"Waiting {delays[attempt]} seconds."
            )
            time.sleep(delays[attempt])

        except (URLError, TimeoutError) as error:
            if attempt == 3:
                raise RuntimeError(str(error))

            print(
                f"Network error. Waiting "
                f"{delays[attempt]} seconds."
            )
            time.sleep(delays[attempt])

    raise RuntimeError("API request failed")


def clean_listing(item, search):
    if not isinstance(item, dict):
        return None

    title = item.get("title")
    price = item.get("price")

    if not title or not isinstance(price, (int, float)):
        return None

    listing_id = item.get("id")
    url = item.get("url") or item.get("link")

    if not listing_id and not url:
        return None

    seller = item.get("seller")
    if not isinstance(seller, dict):
        seller = {}

    reviews_text = str(seller.get("reviews_text") or "")
    reviews_digits = "".join(ch for ch in reviews_text if ch.isdigit())
    reviews_count = int(reviews_digits) if reviews_digits else None

    location = item.get("location")
    if not isinstance(location, str):
        location = item.get("address") if isinstance(item.get("address"), str) else None

    return {
        "id": str(listing_id or url),
        "title": str(title)[:300],
        "price": price,
        "url": url if isinstance(url, str) else "",
        "published": item.get("published"),
        "description": str(item.get("description") or "")[:1200],
        "params": str(item.get("params") or "")[:500],
        "category": item.get("category"),
        "location": location,
        "address": item.get("address"),
        "images": item.get("images") if isinstance(item.get("images"), list) else [],
        "images_count": item.get("images_count"),
        "badges": item.get("badges") if isinstance(item.get("badges"), list) else [],
        "seller": {
            "name": seller.get("name"),
            "type": seller.get("type"),
            "profile_url": seller.get("profile_url"),
            "rating": seller.get("rating"),
            "reviews_count": reviews_count,
            "logo": seller.get("logo"),
            "badges": seller.get("badges") if isinstance(seller.get("badges"), list) else []
        },
        "search_group": search["key"],
        "search_name": search["name"]
    }


def load_history():
    path = Path("data/market-history.json")

    if not path.exists():
        return {"version": 2, "snapshots": []}

    try:
        with path.open("r", encoding="utf-8") as file:
            data = json.load(file)

        if isinstance(data.get("snapshots"), list):
            return data

    except (OSError, json.JSONDecodeError):
        print("WARNING: History file could not be read.")

    return {"version": 2, "snapshots": []}


def main():
    generated_at = datetime.now(timezone.utc).isoformat()
    today = datetime.now(
        ZoneInfo("Europe/Moscow")
    ).date().isoformat()

    all_listings = {}
    search_results = []

    # Rotate one discovery niche per day to stay inside the free monthly allowance.
    rotation_index = (datetime.now(ZoneInfo("Europe/Moscow")).date().toordinal() - 1) % len(ROTATING_NICHES)
    daily_discovery = ROTATING_NICHES[rotation_index]
    daily_searches = SEARCHES + [daily_discovery]

    for number, search in enumerate(daily_searches, start=1):
        print(
            f"\nSEARCH {number}/{len(daily_searches)}: "
            f"{search['name']}"
        )

        params = {
            "location": "moskva",
            "category": search["category"],
            "radius_km": "100",
            "sort": "newest",
            "page": "1"
        }
        if search.get("q"):
            params["q"] = search["q"]

        payload = api_request(params)
        listings = payload.get("listings")

        if not isinstance(listings, list):
            raise RuntimeError(
                f"Unexpected response for {search['name']}"
            )

        ids = []

        for item in listings:
            cleaned = clean_listing(item, search)

            if not cleaned:
                continue

            listing_id = cleaned["id"]
            ids.append(listing_id)

            if listing_id not in all_listings:
                all_listings[listing_id] = cleaned
                all_listings[listing_id]["search_groups"] = [
                    search["key"]
                ]
            elif search["key"] not in all_listings[
                listing_id
            ]["search_groups"]:
                all_listings[listing_id][
                    "search_groups"
                ].append(search["key"])

        search_results.append({
            "key": search["key"],
            "name": search["name"],
            "category": search["category"],
            "total_found": payload.get("total"),
            "count_returned": len(listings),
            "unique_count": len(set(ids)),
            "credits_used": payload.get("credits_used"),
            "ids": sorted(set(ids))
        })

        print(
            f"Found: {len(listings)}; "
            f"credits: {payload.get('credits_used')}"
        )

        if number < len(daily_searches):
            time.sleep(3)

    daily_credits = sum(int(x.get("credits_used") or 0) for x in search_results)
    if daily_credits > 30:
        raise RuntimeError(
            f"Daily credit guard exceeded: {daily_credits} > 30. "
            "Results were not saved to avoid unexpected API spending."
        )

    listings_for_history = list(all_listings.values())

    # Aggregate sellers from the listings already fetched; no extra API calls.
    seller_map = {}
    for listing in listings_for_history:
        seller = listing.get("seller") or {}
        profile_url = seller.get("profile_url")
        if not profile_url:
            continue
        entry = seller_map.setdefault(profile_url, {
            "name": seller.get("name"),
            "type": seller.get("type"),
            "profile_url": profile_url,
            "rating": seller.get("rating"),
            "reviews_count": seller.get("reviews_count"),
            "sample_listings_count": 0,
            "sample_price_sum": 0,
            "sample_prices": [],
            "search_groups": []
        })
        entry["sample_listings_count"] += 1
        entry["sample_price_sum"] += int(listing.get("price") or 0)
        entry["sample_prices"].append(int(listing.get("price") or 0))
        for group in listing.get("search_groups", []):
            if group not in entry["search_groups"]:
                entry["search_groups"].append(group)

    sellers = []
    for seller in seller_map.values():
        prices = seller.pop("sample_prices")
        seller["sample_average_price"] = round(
            seller.pop("sample_price_sum") / max(1, len(prices))
        )
        seller["sample_min_price"] = min(prices) if prices else None
        seller["sample_max_price"] = max(prices) if prices else None
        sellers.append(seller)

    sellers.sort(
        key=lambda x: (x["sample_listings_count"], x.get("rating") or 0),
        reverse=True
    )

    public_result = {
        "generated_at": generated_at,
        "source": "API.SH Avito Search",
        "location": "Москва, радиус 100 км",
        "searches": search_results,
        "discovery_niche": daily_discovery["key"],
        "credits_used": daily_credits,
        "total_found": sum(
            int(x.get("total_found") or 0)
            for x in search_results
        ),
        "count_returned": len(all_listings),
        "seller_count_in_sample": len(sellers),
        "sellers": sellers,
        "listings": listings_for_history
    }

    Path("data").mkdir(exist_ok=True)

    with open(
        "ami-search-public.json", "w", encoding="utf-8"
    ) as file:
        json.dump(
            public_result, file,
            ensure_ascii=False, indent=2
        )

    # Загружаем прежнюю историю, не удаляя старые записи.
    history = load_history()

    snapshot = {
        "date": today,
        "generated_at": generated_at,
        "searches": search_results,
        "discovery_niche": daily_discovery["key"],
        "credits_used": daily_credits,
        "count_listings": len(listings_for_history),
        "seller_count_in_sample": len(sellers),
        "sellers": sellers,
        "listings": listings_for_history
    }

    snapshots = [
        x for x in history["snapshots"]
        if x.get("date") != today
    ]

    snapshots.append(snapshot)
    snapshots.sort(key=lambda x: x.get("date", ""))

    history = {
        "version": 2,
        "updated_at": generated_at,
        "snapshots": snapshots[-45:]
    }

    with open(
        "data/market-history.json", "w", encoding="utf-8"
    ) as file:
        json.dump(
            history, file,
            ensure_ascii=False, separators=(",", ":")
        )

    archive = {
        "generated_at": generated_at,
        "searches": search_results,
        "discovery_niche": daily_discovery["key"],
        "credits_used": daily_credits,
        "count_unique": len(all_listings),
        "seller_count_in_sample": len(sellers),
        "sellers": sellers,
        "listings": listings_for_history
    }

    with open(
        "ami-search-test.json", "w", encoding="utf-8"
    ) as file:
        json.dump(
            archive, file,
            ensure_ascii=False, indent=2
        )

    print("\nAMI SEARCH COMPLETED")
    print(f"Unique listings: {len(all_listings)}")
    print(f"Seller profiles in sample: {len(sellers)}")
    print(f"Searches: {len(daily_searches)}")
    print(f"Credits used today: {daily_credits}/30")
    print(f"Discovery niche: {daily_discovery['name']}")
    print(f"History days: {len(history['snapshots'])}")
    print(
        "History listings saved: "
        f"{len(listings_for_history)}"
    )
    print("History format: version 2")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(f"\nAMI ERROR: {error}")
        sys.exit(1)
