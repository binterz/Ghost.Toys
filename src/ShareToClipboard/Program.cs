using Microsoft.Windows.AppLifecycle;
using System.Windows;
using Windows.ApplicationModel.Activation;

namespace ShareToClipboard;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        AppActivationArguments activationArguments;
        try
        {
            activationArguments = AppInstance.GetCurrent().GetActivatedEventArgs();
        }
        catch
        {
            return 1;
        }

        if (activationArguments.Kind != ExtendedActivationKind.ShareTarget ||
            activationArguments.Data is not ShareTargetActivatedEventArgs shareTargetArguments)
        {
            return 0;
        }

        var shareOperation = shareTargetArguments.ShareOperation;
        var application = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        application.Startup += async (_, _) =>
        {
            shareOperation.ReportStarted();
            try
            {
                var copyService = new ShareCopyService();
                await copyService.CopyAsync(
                    new WindowsShareDataSource(shareOperation.Data),
                    new WindowsClipboardWriter());
                shareOperation.ReportCompleted();
                application.Shutdown();
            }
            catch (Exception exception)
            {
                shareOperation.ReportError(exception.Message);
                application.Shutdown(1);
            }
        };

        return application.Run();
    }
}