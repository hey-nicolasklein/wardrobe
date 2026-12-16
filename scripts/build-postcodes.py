"""Rebuild FORM's German postcode index from a GeoNames DE.zip (CC BY 4.0)."""
import csv
import gzip
import io
import sys
import zipfile
from pathlib import Path

regions = {
    "BY": "Bayern", "BE": "Berlin", "NI": "Niedersachsen",
    "MV": "Mecklenburg-Vorpommern", "SN": "Sachsen",
    "ST": "Sachsen-Anhalt", "TH": "Thüringen",
}

places = {}
with zipfile.ZipFile(sys.argv[1]) as archive, archive.open("DE.txt") as source:
    for row in csv.reader(io.TextIOWrapper(source, encoding="utf-8"), delimiter="\t"):
        country, code, name, region, state = row[:5]
        lat, lon = row[9:11]
        if (country != "DE" or len(code) != 5 or not code.isdigit()
                or not (47 < float(lat) < 56 and 5 < float(lon) < 16)):
            raise ValueError(f"Unexpected postcode data for {code}")
        places.setdefault((code, name), (regions.get(state, region), lat, lon))

target = Path(__file__).resolve().parents[1] / "apps/mobile/assets/weather/de-postcodes.tsv.gz"
target.parent.mkdir(parents=True, exist_ok=True)
with target.open("wb") as file, gzip.GzipFile(filename="", fileobj=file, mode="wb", mtime=0) as out:
    for key in sorted(places):
        out.write(("\t".join((*key, *places[key])) + "\n").encode())
