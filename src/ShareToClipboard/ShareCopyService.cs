namespace ShareToClipboard;

public sealed class ShareCopyService
{
    private static readonly ShareDataFormat[] SupportedFormats =
    [
        ShareDataFormat.StorageItems,
        ShareDataFormat.WebLink,
        ShareDataFormat.Uri,
        ShareDataFormat.Text,
        ShareDataFormat.Html,
        ShareDataFormat.RichText,
        ShareDataFormat.Bitmap
    ];

    public async Task<ShareCopyResult> CopyAsync(ISharedDataSource source, IClipboardWriter clipboard)
    {
        ArgumentNullException.ThrowIfNull(source);
        ArgumentNullException.ThrowIfNull(clipboard);

        var copiedFormats = new List<ShareDataFormat>();
        var failures = new List<ShareCopyFailure>();

        foreach (var format in SupportedFormats)
        {
            if (!source.Contains(format))
            {
                continue;
            }

            try
            {
                var value = await source.GetDataAsync(format);
                if (value is null)
                {
                    failures.Add(new ShareCopyFailure(format, "The shared format did not provide a value."));
                    continue;
                }

                clipboard.SetData(format, value);
                copiedFormats.Add(format);
            }
            catch (Exception exception)
            {
                failures.Add(new ShareCopyFailure(format, exception.Message));
            }
        }

        if (copiedFormats.Count == 0)
        {
            var message = failures.Count == 0
                ? "The share did not contain a supported clipboard format."
                : "No shared content could be copied to the clipboard.";
            throw new ShareCopyException(message, failures);
        }

        try
        {
            await clipboard.FlushAsync();
        }
        catch (Exception exception)
        {
            failures.Add(new ShareCopyFailure(ShareDataFormat.Clipboard, exception.Message));
            throw new ShareCopyException("The clipboard could not be updated.", failures);
        }

        return new ShareCopyResult(copiedFormats, failures);
    }
}