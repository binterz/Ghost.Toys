using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.Streams;

namespace ShareToClipboard;

internal sealed class WindowsClipboardWriter : IClipboardWriter
{
    private readonly DataPackage dataPackage = new()
    {
        RequestedOperation = DataPackageOperation.Copy
    };

    public void SetData(ShareDataFormat format, object value)
    {
        switch (format)
        {
            case ShareDataFormat.StorageItems:
                dataPackage.SetStorageItems((IEnumerable<IStorageItem>)value);
                break;
            case ShareDataFormat.WebLink:
                dataPackage.SetWebLink((Uri)value);
                break;
            case ShareDataFormat.Uri:
                dataPackage.SetUri((Uri)value);
                break;
            case ShareDataFormat.Text:
                dataPackage.SetText((string)value);
                break;
            case ShareDataFormat.Html:
                dataPackage.SetHtmlFormat((string)value);
                break;
            case ShareDataFormat.RichText:
                dataPackage.SetRtf((string)value);
                break;
            case ShareDataFormat.Bitmap:
                dataPackage.SetBitmap((RandomAccessStreamReference)value);
                break;
            default:
                throw new ArgumentOutOfRangeException(nameof(format), format, "Unsupported clipboard data format.");
        }
    }

    public Task FlushAsync()
    {
        Clipboard.SetContent(dataPackage);
        Clipboard.Flush();
        return Task.CompletedTask;
    }
}