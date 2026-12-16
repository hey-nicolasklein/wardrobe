"""Install the pre-stateless wardrobe in a separate, local-only simulator app."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MOBILE = ROOT / "apps/mobile"
CACHE = ROOT / ".verify/backup"
REMOTE = "/home/Nicolas/backups/form-production/pre-stateless-migration/20261215T145603Z"
BUNDLE = "de.nicolasklein.form.dev.seed"
API = "http://127.0.0.1:4144/"
TABLES = """wardrobe_items source_photos item_traits generation_attempts shelf_image_versions
            looks look_items character_sheets private_assets try_on_photos
            look_collections look_collection_entries""".split()


def backup(name):
    target = CACHE / name
    if not target.is_file():
        temp = target.with_suffix(".partial")
        with temp.open("wb") as stream:
            subprocess.run(["ssh", "-T", "stargate", f"cat {REMOTE}/{name}"],
                           stdout=stream, check=True)
        temp.replace(target)
    return target


def records():
    # Let Postgres decode arrays, timestamps and jsonb. No exposed ports, host
    # credentials, persistent volumes or connection to either local database.
    query = ", ".join(
        f"'{table}', (SELECT json_agg(t) FROM {table} t)"
        for table in TABLES)
    script = f"""
        initdb -D /tmp/pg --no-locale -E UTF8 -A trust >/dev/null
        pg_ctl -D /tmp/pg -l /tmp/log -o "-h ''" -w start >/dev/null
        pg_restore --no-owner --no-acl -e -d postgres {' '.join('-t ' + t for t in TABLES)}
        psql -XAt -v ON_ERROR_STOP=1 -c "SELECT json_build_object({query})"
    """
    with backup("postgres.dump").open("rb") as stream:
        raw = subprocess.check_output([
            "docker", "run", "--rm", "-i", "--network", "none", "--user", "postgres",
            "postgres:17-alpine", "sh", "-ec", script], stdin=stream)
    return {key: rows or [] for key, rows in json.loads(raw).items()}


def objects():
    # MinIO verifies and joins inline data and bitrot-protected parts. Run on
    # a temporary copy, since starting MinIO can change its own metadata.
    dest = CACHE / "objects"
    if not dest.exists():
        with tempfile.TemporaryDirectory(dir=CACHE) as tmp:
            work = Path(tmp)
            with tarfile.open(backup("object-storage.tar.gz")) as archive:
                for entry in archive:
                    if not entry.isfile():
                        continue
                    target = (work / entry.name).resolve()
                    if not target.is_relative_to(work / "object-storage"):
                        raise ValueError("Invalid archive path")
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with archive.extractfile(entry) as source, target.open("xb") as out:
                        shutil.copyfileobj(source, out)
            (work / "out").mkdir()
            subprocess.run([
                "docker", "run", "--rm", "--network", "none", "-v", f"{work}:/seed",
                "--entrypoint", "sh", "minio/minio:RELEASE.2025-09-07T16-13-09Z", "-ec",
                """
                minio server /seed/object-storage >/tmp/server.log 2>&1 &
                export MC_HOST_seed=http://minioadmin:minioadmin@127.0.0.1:9000
                mc ready seed >/dev/null
                mc mirror --quiet seed/form-private-media /seed/out >/dev/null
                """], check=True, timeout=180)
            (work / "out").rename(dest)
    return dest


def fields(row, names):
    return {re.sub("_(.)", lambda m: m[1].upper(), key): row[key] for key in names.split()}


def manifest(data, directory):
    # This snapshot has exactly one wardrobe owner and unrelated test assets.
    owner, = {r["account_id"] for r in data["wardrobe_items"]}

    def rows(table):
        return [r for r in data[table] if r.get("account_id", owner) == owner
                and not r.get("deleted_at")]

    generated = """id state model quality provider_request_id cost_microunits
                   failure_category created_at finished_at"""

    def generation(row):
        return dict(fields(row, generated), size=row["output_size"])

    photos = {r["id"]: fields(r, "id asset_id created_at") for r in rows("source_photos")}
    traits = {r["wardrobe_item_id"]: fields(r, "warmth kind brand formality")
              for r in rows("item_traits")}
    details = []
    for row in rows("wardrobe_items"):
        item = fields(row, """id source_photo_id state status current_shelf_image_version_id
                              record_version created_at updated_at""")
        item.update(metadata=fields(row, "name category colors notes"), traits=traits.get(row["id"]))
        versions = [dict(fields(v, """id wardrobe_item_id generation_attempt_id keyed_asset_id
                                       transparent_asset_id quality prompt_version kept_at"""),
                         size=v["output_size"])
                    for v in rows("shelf_image_versions") if v["wardrobe_item_id"] == row["id"]]
        attempts = [dict(generation(a), **fields(a, """wardrobe_item_id source_photo_id
                         detection_proposal_id reviewed_metadata prompt_version
                         parent_shelf_image_version_id keyed_asset_id transparent_asset_id"""),
                         feedback=a["refinement_instruction"], usage=a["provider_usage"],
                         costBreakdown=None)
                    for a in rows("generation_attempts") if a["wardrobe_item_id"] == row["id"]]
        details.append(dict(wardrobeItem=item, sourcePhoto=photos[row["source_photo_id"]],
                            shelfImageVersions=sorted(versions, key=lambda v: v["keptAt"], reverse=True),
                            generationAttempts=attempts))

    sheets = [dict(generation(r), **fields(r, "reference_asset_ids note asset_id active"))
              for r in rows("character_sheets") if r["state"] == "ready"]
    looks = []
    links = sorted(rows("look_items"), key=lambda r: r["ordinal"])
    for row in rows("looks"):
        if row["state"] != "ready" or row["proposal"]:
            continue
        looks.append(dict(generation(row), **fields(row, """kind asset_id character_sheet_id
                          parent_look_id base_asset_id feed_asset_id"""),
                          wardrobeItemIds=[l["wardrobe_item_id"] for l in links if l["look_id"] == row["id"]],
                          concept=row["planned_concept"], liked=bool(row["liked_at"]),
                          settings=dict(occasion=row["occasion"], style="candid", completion="wardrobe",
                                        categories=row["category_constraints"])))
    ids = {look["id"] for look in looks}
    entries = sorted(rows("look_collection_entries"), key=lambda r: r["added_at"], reverse=True)
    collections = [dict(fields(c, "id name emoji"), lookIds=[
        e["look_id"] for e in entries if e["collection_id"] == c["id"] and e["look_id"] in ids])
        for c in rows("look_collections")]
    saved_images = {look[key] for look in looks for key in ("assetId", "feedAssetId")}
    media = {}
    for asset in rows("private_assets"):
        if asset["state"] != "ready" or asset["purpose"] == "generation-reference":
            continue
        if asset["purpose"] == "look" and asset["id"] not in saved_images:
            continue
        path = (directory / asset["object_key"]).resolve()
        if not path.is_relative_to(directory / "accounts") or path.stat().st_size != asset["byte_size"]:
            raise ValueError(f"Invalid asset {asset['id']}")
        media[asset["id"]] = str(path)
    # A saved try-on can outlive its deleted base photo.
    for look in looks:
        if look["baseAssetId"] not in media:
            look["baseAssetId"] = None
    return dict(details=details, sheets=sheets, looks=looks, media=media, scope=API,
                collections=collections, bases=[r["asset_id"] for r in rows("try_on_photos")])


def install(device, stage):
    # Change only a copy of the development build. Never uninstall or write
    # to the regular FORM development or production containers.
    app = stage / "Seed.app"
    shutil.copytree(MOBILE / "build/ios/iphonesimulator/Runner.app", app, symlinks=True)
    for key, value in [("CFBundleIdentifier", BUNDLE), ("CFBundleDisplayName", "FORM Seed")]:
        subprocess.run(["plutil", "-replace", key, "-string", value, app / "Info.plist"], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
    sim = ["xcrun", "simctl"]
    subprocess.run([*sim, "install", device, app], check=True)
    container = Path(subprocess.check_output(
        [*sim, "get_app_container", device, BUNDLE, "data"], text=True).strip())
    if not container.is_absolute() or device.upper() not in container.parts:
        raise ValueError("Unexpected simulator data container")
    support = container / "Library/Application Support"
    support.mkdir(parents=True, exist_ok=True)
    for name in ["media", "form.sqlite", "form.sqlite-wal", "form.sqlite-shm", "form.sqlite-journal"]:
        target = support / name
        if target.exists():
            target.rename(stage / ("previous-" + name))
    for name in ["media", "form.sqlite"]:
        shutil.move(stage / name, support / name)
    print("Open FORM Seed on the simulator.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", help="Booted simulator UDID. Omit for a dry run.")
    args = parser.parse_args()
    os.umask(0o077)
    CACHE.mkdir(parents=True, exist_ok=True)
    if args.device:
        if not re.fullmatch(r"[a-fA-F0-9-]{36}", args.device):
            parser.error("Pass an explicit simulator UDID")
        subprocess.run(["fvm", "flutter", "build", "ios", "--simulator", "--debug",
                        "--flavor", "development", f"--dart-define=FORM_API_BASE_URL={API}"],
                       cwd=MOBILE, check=True)
    with tempfile.TemporaryDirectory(dir=CACHE) as tmp:
        stage = Path(tmp)
        payload = manifest(records(), objects())
        (stage / "manifest.json").write_text(json.dumps(payload))
        subprocess.run(["fvm", "flutter", "test", "--no-pub", "--reporter", "expanded",
                        "tool/seed_simulator.dart"], cwd=MOBILE,
                       env={**os.environ, "FORM_SEED_STAGE": str(stage)}, check=True)
        if args.device:
            install(args.device, stage)


if __name__ == "__main__":
    main()
