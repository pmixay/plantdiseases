#!/bin/bash
# Writes PlantDiseases.xcodeproj. Run again after adding source files or changing the
# Android questionnaire, translations, care tables, strings, colours or vector drawables.
set -euo pipefail
cd "$(dirname "$0")"
python3 android_content.py > App/AndroidContent.json
python3 android_resources.py App
xcodegen generate
