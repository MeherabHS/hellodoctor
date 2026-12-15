#!/usr/bin/env python3
"""Prints one OCI label from `docker buildx imagetools inspect --format '{{json .Image}}'`.

Usage: oci_label.py IMAGE_JSON LABEL
The JSON is a single image config, or (for an index) a map of platform to
image config, in which case linux/amd64 is used.
"""

import json
import sys

image = json.load(open(sys.argv[1], encoding="utf-8"))
if "config" not in image:
    image = image.get("linux/amd64") or next(iter(image.values()))
print(image.get("config", {}).get("Labels", {}).get(sys.argv[2], ""))
