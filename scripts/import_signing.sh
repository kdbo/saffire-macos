#!/bin/bash
set -euo pipefail
umask 077
: "${RUNNER_TEMP:?}" "${GITHUB_ENV:?}"
: "${SIGNING_CERTIFICATE_BASE64:?}" "${P12_PASSWORD:?}"
: "${APP_PROFILE_BASE64:?}" "${DRIVER_PROFILE_BASE64:?}"

python3 - <<'PY'
import base64, binascii, os
from pathlib import Path
folder = Path(os.environ['RUNNER_TEMP'])
files = [('SIGNING_CERTIFICATE_BASE64', 'signing.p12'),
                         ('APP_PROFILE_BASE64', 'app.provisionprofile'),
                         ('DRIVER_PROFILE_BASE64', 'driver.provisionprofile')]
if os.environ.get('CONTROL_PANEL_APP_PROFILE_BASE64'):
    files.append(('CONTROL_PANEL_APP_PROFILE_BASE64', 'control-panel.provisionprofile'))
for secret, filename in files:
    encoded = ''.join(os.environ[secret].split())
    try:
        decoded = base64.b64decode(encoded, validate=True)
    except (binascii.Error, ValueError):
        raise SystemExit(f'{secret}: invalid Base64; replace it using the original file.')
    if not decoded:
        raise SystemExit(f'{secret}: decoded file is empty.')
    (folder / filename).write_bytes(decoded)
PY

SIGNING_KEYCHAIN="$RUNNER_TEMP/saffire-signing.keychain-db"
SIGNING_PASSWORD=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
security create-keychain -p "$SIGNING_PASSWORD" "$SIGNING_KEYCHAIN"
security set-keychain-settings -lut 21600 "$SIGNING_KEYCHAIN"
security unlock-keychain -p "$SIGNING_PASSWORD" "$SIGNING_KEYCHAIN"
security import "$RUNNER_TEMP/signing.p12" -P "$P12_PASSWORD" \
  -k "$SIGNING_KEYCHAIN" -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
  -k "$SIGNING_PASSWORD" "$SIGNING_KEYCHAIN" >/dev/null
security list-keychains -d user -s "$SIGNING_KEYCHAIN" "$HOME/Library/Keychains/login.keychain-db"
python3 - <<'PY'
import os
from pathlib import Path
folder = Path(os.environ['RUNNER_TEMP'])
with open(os.environ['GITHUB_ENV'], 'a') as output:
    output.write(f'APP_PROFILE={folder / "app.provisionprofile"}\n')
    output.write(f'DRIVER_PROFILE={folder / "driver.provisionprofile"}\n')
    if (folder / 'control-panel.provisionprofile').exists():
        output.write(f'PANEL_PROFILE={folder / "control-panel.provisionprofile"}\n')
PY
