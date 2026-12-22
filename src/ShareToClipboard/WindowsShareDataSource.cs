using Windows.ApplicationModel.DataTransfer;

namespace ShareToClipboard;

internal sealed class WindowsShareDataSource(DataPackageView data) : ISharedDataSource
{
    public bool Contains(ShareDataFormat format)
    {
        var standardFormat = GetStandardFormat(format);
        return standardFormat is not null && data.Contains(standardFormat);
    }

    public async Task<object?> GetDataAsync(ShareDataFormat format) => format switch
    {
        ShareDataFormat.StorageItems => await data.GetStorageItemsAsync(),
        ShareDataFormat.WebLink => await data.GetWebLinkAsync(),
        ShareDataFormat.Uri => await data.GetUriAsync(),
        ShareDataFormat.Text => await data.GetTextAsync(),
        ShareDataFormat.Html => await data.GetHtmlFormatAsync(),
        ShareDataFormat.RichText => await data.GetRtfAsync(),
        ShareDataFormat.Bitmap => await data.GetBitmapAsync(),
        _ => throw new ArgumentOutOfRangeException(nameof(format), format, "Unsupported share data format.")
    };

    private static string? GetStandardFormat(ShareDataFormat format) => format switch
    {
        ShareDataFormat.StorageItems => StandardDataFormats.StorageItems,
        ShareDataFormat.WebLink => StandardDataFormats.WebLink,
        ShareDataFormat.Uri => StandardDataFormats.Uri,
        ShareDataFormat.Text => StandardDataFormats.Text,
        ShareDataFormat.Html => StandardDataFormats.Html,
        ShareDataFormat.RichText => StandardDataFormats.Rtf,
        ShareDataFormat.Bitmap => StandardDataFormats.Bitmap,
        _ => null
    };
}