namespace ShareToClipboard;

public enum ShareDataFormat
{
    StorageItems,
    WebLink,
    Uri,
    Text,
    Html,
    RichText,
    Bitmap,
    Clipboard
}

public interface ISharedDataSource
{
    bool Contains(ShareDataFormat format);

    Task<object?> GetDataAsync(ShareDataFormat format);
}

public interface IClipboardWriter
{
    void SetData(ShareDataFormat format, object value);

    Task FlushAsync();
}

public sealed record ShareCopyFailure(ShareDataFormat Format, string Message);

public sealed record ShareCopyResult(
    IReadOnlyList<ShareDataFormat> CopiedFormats,
    IReadOnlyList<ShareCopyFailure> Failures);

public sealed class ShareCopyException : Exception
{
    public ShareCopyException(string message, IReadOnlyList<ShareCopyFailure> failures)
        : base(message)
    {
        Failures = failures;
    }

    public IReadOnlyList<ShareCopyFailure> Failures { get; }
}