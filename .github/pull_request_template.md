## Summary

<!-- What changes and why. Link the issue (Fixes #...). -->

## Testing

<!-- What you ran and where (Linux / Windows, Godot version), the smoke count
     ("SMOKE summary: N features OK"), and the CI result (overlay-tests). -->

## Checklist

- [ ] User settings preserved across update (no reset, migration if format or location changed).
      **How existing user data is preserved or migrated:**
      <!-- Required: one or two sentences, e.g. "no settings change", "new key
           with a default, old files load unchanged", "renamed key in
           LEGACY_RENAMED_KEYS, covered by upgrade_vN". -->
- [ ] verify_isolation.sh passes (incl. upgrade tests)
- [ ] No secrets, tokens or user data in code, fixtures or logs
