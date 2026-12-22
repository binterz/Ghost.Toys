# Windows Share Target integration

Use this guidance when changing or verifying the `ShareToClipboard` app.

## Behavior and boundaries

- This app registers with the Windows Share sheet through `Package.appxmanifest` and the `windows.shareTarget` extension. It does not add commands to browser-specific context menus.
- Keep `ShareDataFormat`, `ShareCopyService`, and the Windows adapters in sync with the manifest formats and tests.
- Standard formats are copied as text, HTML, RTF, URI/web link, bitmap stream reference, or storage-item references. Shared files are not downloaded or duplicated; their file items are placed on the clipboard.
- Preserve each available format in the destination `DataPackage`, call `Clipboard.Flush()` before reporting the share complete, and report a share error if no format can be copied.
- Add formats only when the Windows share API provides a meaningful way to read and set them. Arbitrary custom data formats cannot be generically cloned; `SupportsAnyFileType` is for general file sharing through `StorageItems`.

## Package identity and installation

- Share Target activation requires package identity and Windows 10 version 2004 (build 19041) or later.
- The package publisher in `Package.appxmanifest` must exactly match the signing certificate subject.
- `Package.ps1` publishes a self-contained app, stages the manifest and generated PNG assets, creates an MSIX with the Windows SDK `MakeAppx.exe`, and signs it with a current-user certificate selected by thumbprint.
- Install the signing certificate in a trusted certificate store before running `Install.ps1`; use `Uninstall.ps1` to remove the current user's package registration.

## Verification

Run the full test project with:

```powershell
dotnet test .\tests\ShareToClipboard.Tests\ShareToClipboard.Tests.csproj
```

The tests cover all standard format combinations, missing/failing data, clipboard flush failure, and the manifest's Share Target declarations. A final interactive check requires installing the signed package and choosing **Copy to Clipboard** from a Windows Share sheet.