using System.Diagnostics;
using System.Reflection;

namespace ShareToClipboard.Installer;

internal static class Program
{
    private const string PackageResourceName = "ShareToClipboard.Installer.GitHub.msix";

    private static async Task<int> Main(string[] args)
    {
        if (args.Length > 0)
        {
            if (args.Length == 2 && args[0] == "--extract-only")
            {
                try
                {
                    await ExtractPackageAsync(args[1]);
                    return 0;
                }
                catch (Exception exception)
                {
                    Console.Error.WriteLine($"Unable to extract the embedded package: {exception.Message}");
                    return 1;
                }
            }

            Console.Error.WriteLine("Usage: ShareToClipboardInstaller.exe [--extract-only <new-file-path>]");
            return 2;
        }

        string? temporaryDirectory = null;
        try
        {
            if (!OperatingSystem.IsWindows())
            {
                throw new PlatformNotSupportedException("This installer is only supported on Windows.");
            }

            temporaryDirectory = Path.Combine(Path.GetTempPath(), $"GhostToysInstaller-{Guid.NewGuid():N}");
            Directory.CreateDirectory(temporaryDirectory);
            var packagePath = Path.Combine(temporaryDirectory, "ShareToClipboard-GitHub.msix");
            await ExtractPackageAsync(packagePath);

            Console.WriteLine("Installing Copy to Clipboard for the current Windows user...");
            var windowsDirectory = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            var powershellPath = Path.Combine(windowsDirectory, "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
            if (!File.Exists(powershellPath))
            {
                throw new FileNotFoundException("Windows PowerShell was not found at its system location.", powershellPath);
            }

            var startInfo = new ProcessStartInfo
            {
                FileName = powershellPath,
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                CreateNoWindow = true
            };
            startInfo.ArgumentList.Add("-NoLogo");
            startInfo.ArgumentList.Add("-NoProfile");
            startInfo.ArgumentList.Add("-NonInteractive");
            startInfo.ArgumentList.Add("-Command");
            startInfo.ArgumentList.Add("$ErrorActionPreference = 'Stop'; try { Add-AppxPackage -Path $env:GHOST_TOYS_MSIX_PATH; exit 0 } catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }");
            startInfo.Environment["GHOST_TOYS_MSIX_PATH"] = packagePath;

            using var process = new Process { StartInfo = startInfo };
            if (!process.Start())
            {
                throw new InvalidOperationException("Windows PowerShell could not be started.");
            }

            var standardOutputTask = process.StandardOutput.ReadToEndAsync();
            var standardErrorTask = process.StandardError.ReadToEndAsync();
            await process.WaitForExitAsync();
            var standardOutput = await standardOutputTask;
            var standardError = await standardErrorTask;
            if (!string.IsNullOrWhiteSpace(standardOutput))
            {
                Console.Write(standardOutput);
            }
            if (!string.IsNullOrWhiteSpace(standardError))
            {
                Console.Error.Write(standardError);
            }
            if (process.ExitCode != 0)
            {
                throw new InvalidOperationException($"Windows could not install the package (PowerShell exit code {process.ExitCode}). Ensure the MSIX signature is trusted and try again.");
            }

            Console.WriteLine("Copy to Clipboard was installed for the current Windows user.");
            return 0;
        }
        catch (Exception exception)
        {
            Console.Error.WriteLine($"Installation failed: {exception.Message}");
            return 1;
        }
        finally
        {
            if (temporaryDirectory is not null)
            {
                try
                {
                    Directory.Delete(temporaryDirectory, recursive: true);
                }
                catch (IOException exception)
                {
                    Console.Error.WriteLine($"Warning: temporary installer files could not be removed: {exception.Message}");
                }
                catch (UnauthorizedAccessException exception)
                {
                    Console.Error.WriteLine($"Warning: temporary installer files could not be removed: {exception.Message}");
                }
            }
        }
    }

    private static async Task ExtractPackageAsync(string destinationPath)
    {
        var destinationCreated = false;
        try
        {
            var assembly = Assembly.GetExecutingAssembly();
            await using var packageResource = assembly.GetManifestResourceStream(PackageResourceName)
                ?? throw new InvalidOperationException("This installer does not contain its MSIX package.");
            await using (var destination = new FileStream(destinationPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                destinationCreated = true;
                await packageResource.CopyToAsync(destination);
                if (destination.Length == 0)
                {
                    throw new InvalidDataException("The embedded MSIX package is empty.");
                }
            }
        }
        catch
        {
            if (destinationCreated)
            {
                try
                {
                    File.Delete(destinationPath);
                }
                catch (IOException)
                {
                }
                catch (UnauthorizedAccessException)
                {
                }
            }

            throw;
        }
    }
}