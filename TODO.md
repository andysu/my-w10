# TODO

## 1. Switch to a Windows 10 IoT Enterprise LTSC 2021 licence

- **Why:** the reference ISOs are **Enterprise LTSC 2021**, whose security updates end on **12 January 2027**. **IoT Enterprise LTSC 2021** (the same build 19044 and the same LCUs) gets updates until **13 January 2032**.
- **What is needed:** a legitimate Windows 10 IoT Enterprise LTSC 2021 licence (a key or a digital licence from a supplier/OEM).
- **What to change in the builder once the licence is there:**
  - add the IoT LTSC 2021 reference ISOs with their official `SHA256` hashes to `config/build.json` (`referenceIsos`) and `start.ps1`, or change the edition on the installed system with the IoT key;
  - check that Windows Update on the installed system still offers updates after 12 January 2027.
- **Status:** waiting for a licensing decision.
