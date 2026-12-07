# Legacy privileged-cleaning implementation

These sources support legacy signing, quoting, and XPC security regression tests. The `RAMShear` executable does not depend on this target, and the packaging script no longer builds or bundles its helper or installer.

Normal, Extreme, and automatic cleaning run through the unchanged native memory-reclamation engine without privilege elevation. Old privileged-cleaning preferences are removed on startup. Previously installed root-owned helpers are not contacted or removed automatically.
