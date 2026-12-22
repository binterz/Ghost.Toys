using System.Xml.Linq;
using ShareToClipboard;
using Xunit;

namespace ShareToClipboard.Tests;

public sealed class ShareCopyServiceTests
{
    [Fact]
    public async Task CopiesEverySupportedStandardFormatAndFlushesOnce()
    {
        var storageItems = new object[] { new object(), new object() };
        var bitmap = new object();
        var source = new FakeSharedDataSource(
            (ShareDataFormat.StorageItems, storageItems),
            (ShareDataFormat.WebLink, new Uri("https://example.test/")),
            (ShareDataFormat.Uri, new Uri("https://example.test/article")),
            (ShareDataFormat.Text, "plain text"),
            (ShareDataFormat.Html, "<p>rich text</p>"),
            (ShareDataFormat.RichText, @"{\rtf1\ansi rich text}"),
            (ShareDataFormat.Bitmap, bitmap));
        var clipboard = new FakeClipboardWriter();

        var result = await new ShareCopyService().CopyAsync(source, clipboard);

        Assert.Equal(
            new[]
            {
                ShareDataFormat.StorageItems,
                ShareDataFormat.WebLink,
                ShareDataFormat.Uri,
                ShareDataFormat.Text,
                ShareDataFormat.Html,
                ShareDataFormat.RichText,
                ShareDataFormat.Bitmap
            },
            result.CopiedFormats);
        Assert.Empty(result.Failures);
        Assert.Equal(storageItems, clipboard.Values[ShareDataFormat.StorageItems]);
        Assert.Same(bitmap, clipboard.Values[ShareDataFormat.Bitmap]);
        Assert.Equal(1, clipboard.FlushCount);
    }

    [Fact]
    public async Task SkipsMissingFormatsAndReportsErrorWhenNoneAreAvailable()
    {
        var source = new FakeSharedDataSource();
        var clipboard = new FakeClipboardWriter();

        var exception = await Assert.ThrowsAsync<ShareCopyException>(
            () => new ShareCopyService().CopyAsync(source, clipboard));

        Assert.Empty(exception.Failures);
        Assert.Equal(0, clipboard.FlushCount);
    }

    [Fact]
    public async Task ContinuesAfterAFormatReadOrWriteFails()
    {
        var source = new FakeSharedDataSource(
            (ShareDataFormat.Text, (object?)new Func<object?>(() => throw new InvalidOperationException("text unavailable"))),
            (ShareDataFormat.WebLink, new Uri("https://example.test/")),
            (ShareDataFormat.Html, "<p>available</p>"));
        var clipboard = new FakeClipboardWriter(ShareDataFormat.WebLink);

        var result = await new ShareCopyService().CopyAsync(source, clipboard);

        Assert.Equal(new[] { ShareDataFormat.Html }, result.CopiedFormats);
        Assert.Equal(2, result.Failures.Count);
        Assert.Equal(1, clipboard.FlushCount);
    }

    [Fact]
    public async Task ThrowsWhenEveryAdvertisedFormatFails()
    {
        var source = new FakeSharedDataSource(
            (ShareDataFormat.Text, (object?)new Func<object?>(() => throw new InvalidOperationException("read failed"))));
        var clipboard = new FakeClipboardWriter();

        var exception = await Assert.ThrowsAsync<ShareCopyException>(
            () => new ShareCopyService().CopyAsync(source, clipboard));

        Assert.Single(exception.Failures);
        Assert.Equal(ShareDataFormat.Text, exception.Failures[0].Format);
        Assert.Equal(0, clipboard.FlushCount);
    }

    [Fact]
    public async Task ReportsClipboardFlushFailure()
    {
        var source = new FakeSharedDataSource((ShareDataFormat.Text, "text"));
        var clipboard = new FakeClipboardWriter(flushException: new InvalidOperationException("clipboard locked"));

        var exception = await Assert.ThrowsAsync<ShareCopyException>(
            () => new ShareCopyService().CopyAsync(source, clipboard));

        Assert.Contains(exception.Failures, failure => failure.Format == ShareDataFormat.Clipboard);
    }

    [Fact]
    public void ManifestRegistersStandardFormatsAndArbitraryFiles()
    {
        var manifest = XDocument.Load(Path.Combine(AppContext.BaseDirectory, "Package.appxmanifest"));
        XNamespace uap = "http://schemas.microsoft.com/appx/manifest/uap/windows10";
        var declaredFormats = manifest
            .Descendants(uap + "DataFormat")
            .Select(element => element.Value)
            .ToHashSet(StringComparer.Ordinal);

        Assert.Contains("windows.shareTarget", manifest.Descendants(uap + "Extension").Select(element => (string?)element.Attribute("Category")));
        Assert.Contains(uap + "SupportsAnyFileType", manifest.Descendants().Select(element => element.Name));
        Assert.Contains("StorageItems", declaredFormats);
        Assert.Contains("WebLink", declaredFormats);
        Assert.Contains("Uri", declaredFormats);
        Assert.Contains("Text", declaredFormats);
        Assert.Contains("Html", declaredFormats);
        Assert.Contains("Rtf", declaredFormats);
        Assert.Contains("Bitmap", declaredFormats);
    }

    private sealed class FakeSharedDataSource : ISharedDataSource
    {
        private readonly Dictionary<ShareDataFormat, Func<Task<object?>>> values = [];

        public FakeSharedDataSource(params (ShareDataFormat Format, object? Value)[] values)
        {
            foreach (var (format, value) in values)
            {
                this.values.Add(format, () => Task.FromResult(value is Func<object?> read ? read() : value));
            }
        }

        public bool Contains(ShareDataFormat format) => values.ContainsKey(format);

        public Task<object?> GetDataAsync(ShareDataFormat format) => values[format]();
    }

    private sealed class FakeClipboardWriter(
        ShareDataFormat? failingFormat = null,
        Exception? flushException = null) : IClipboardWriter
    {
        public Dictionary<ShareDataFormat, object> Values { get; } = [];

        public int FlushCount { get; private set; }

        public void SetData(ShareDataFormat format, object value)
        {
            if (format == failingFormat)
            {
                throw new InvalidOperationException("write failed");
            }

            Values[format] = value;
        }

        public Task FlushAsync()
        {
            FlushCount++;
            return flushException is null ? Task.CompletedTask : Task.FromException(flushException);
        }
    }
}