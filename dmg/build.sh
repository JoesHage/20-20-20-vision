#!/bin/sh
set -e
cd "$(dirname "$0")/.."
[ -d build/dmg-tools ] || python3 -m venv build/dmg-tools
build/dmg-tools/bin/pip install --quiet --disable-pip-version-check dmgbuild==2.0.0
rm -f build/Glance.dmg
build/dmg-tools/bin/dmgbuild -s dmg/settings.py Glance build/Glance.dmg
echo "Built $PWD/build/Glance.dmg"
