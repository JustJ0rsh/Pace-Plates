#!/usr/bin/env python3
"""Create deterministic App Store screenshot artwork from native Simulator captures."""

from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT.parent))
from screenshot_artwork import CANVAS_SIZE, SCREENS, create_contact_sheet, render_screen

FINAL = ROOT / "final"
SCREENS = [dict(item, source="03-ai.png") if item["source"] == "03-coach.png" else item for item in SCREENS]


def main() -> None:
    FINAL.mkdir(parents=True, exist_ok=True)
    outputs: list[Path] = []
    manifest = {
        "app": "Pace & Plates",
        "version": "2.4",
        "device_class": "iPhone 6.9-inch",
        "dimensions": list(CANVAS_SIZE),
        "format": "PNG, RGB, no alpha",
        "hardware_model": "assets/iphone-model.png",
        "composition": "Generated iPhone hardware asset with deterministic, unmodified Simulator UI compositing",
        "screenshots": [],
    }
    for item in SCREENS:
        output = FINAL / str(item["output"])
        render_screen(ROOT, item).save(output, format="PNG", optimize=True)
        outputs.append(output)
        manifest["screenshots"].append(
            {
                "file": output.name,
                "source": f"raw/{item['source']}",
                "headline": item["headline"],
                "subhead": item["subhead"],
            }
        )
    (ROOT / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    create_contact_sheet(outputs, ROOT / "contact-sheet.jpg")


if __name__ == "__main__":
    main()
