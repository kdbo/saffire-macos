# Install or replace the diagnostic app

This package contains a development-signed diagnostic app and driver for the
Macs registered in its provisioning profiles. Keep the previous working ZIP
or DMG as a fallback. System Integrity Protection stays enabled.

## Replace an existing installation

1. Quit the diagnostic app, Safwire Driver Installer and audio applications.
2. Extract the ZIP. Open Terminal in the extracted directory containing
   `ASFW.app` and `install.sh`.
3. Copy the new app to a temporary staging directory and verify its signature:

   ```bash
   testdir=$(mktemp -d /private/tmp/saffire-install.XXXXXX)
   ditto --norsrc --noextattr --noqtn ./ASFW.app "$testdir/ASFW.app"
   codesign --verify --deep --strict --verbose=2 "$testdir/ASFW.app"
   ```

4. After verification succeeds, run this block in the same Terminal window.
   It preserves the previous diagnostic app before installing the new one:

   ```bash
   osascript -e 'quit app id "be.kdbo.saffire"' 2>/dev/null || true
   sleep 2
   if pgrep -f '/Contents/MacOS/ASFW([[:space:]]|$)' >/dev/null; then
     echo 'The diagnostic app is still running. Quit it, then repeat this block.'
   else
     if [ -e /Applications/SaffireDevelopment.app ]; then
       sudo mv /Applications/SaffireDevelopment.app "$testdir/SaffireDevelopment-previous.app"
     fi
     bash ./install.sh "$testdir/ASFW.app"
     echo "Previous app, if present: $testdir/SaffireDevelopment-previous.app"
   fi
   ```

The installer opens `/Applications/SaffireDevelopment.app` and prints the
running app path. Confirm that this is the app you are using. A previous app
must be closed before it is moved: otherwise macOS can reopen the old process
instead of launching the new copy.

## Activate the driver update

1. In the diagnostic app, open **Overview → Driver Management → Install**.
2. Approve the extension in macOS if prompted. Restart if requested.
3. Run `systemextensionsctl list` and check that `be.kdbo.saffire.driver` shows
   this package's build number as activated and enabled.
4. Check audio and MIDI before continuing other tests.

Replacing the app alone does not activate its embedded driver. Use Driver
Management after each update. The installer preserves system security settings.

## Export diagnostic logs

Open **System Logs → Save Logs…** in the diagnostic app. Keep polling active
and clear the search filter before exporting. Export soon after reproducing
an issue so the initial driver messages remain in the ring buffer.
