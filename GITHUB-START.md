# NetPilot source import into GitHub/Codex

This repository contains the existing v0.9 experimental LuCI/OpenWrt implementation.
It is **source code, not a built OpenWrt firmware or production-ready package**.
The upload was assembled from the previously produced v0.9 VMware test archive;
no new code was compiled or run as firmware.

## Import into an empty GitHub repository (Windows PowerShell)

Extract the ZIP to `C:\NetPilotSource`, then:

```powershell
cd C:\NetPilotSource
# If needed: install Git for Windows before proceeding.
git init
git branch -M main
git add .
git commit -m "Import NetPilot v0.9 source"
git remote add origin https://github.com/miladfly/netpilot.git
git push -u origin main
```

For non-empty repositories, do not run a force push. Check existing changes first.

## What to ask Codex first

1. Audit shell/ucode/LuCI/rpcd components and security boundaries.
2. Add a standard OpenWrt package Makefile and reproducible CI builds.
3. Build and test x86-64 package before firmware targets.
4. Assess target compatibility and kernel modules for each physical router.
5. Report exactly what was executed and mark unsupported functionality honestly.

Remember: no credentials, private keys or live VPN configuration files should be committed.
