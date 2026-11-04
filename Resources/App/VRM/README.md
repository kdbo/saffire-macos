# VRM resources

The DSP-capable applications load `vrm.dat` and `vrm.xml` from their bundled
`Contents/Resources/VRM` directory. The coefficient files are not included in
this source tree.

`config/vrm-assets.json` records the required revision and checksums.
`scripts/stage_vrm_assets.py` validates and stages matching resources for the
build. Packaging verifies the bundled files and provenance.

See `docs/building.md` for asset staging commands.
