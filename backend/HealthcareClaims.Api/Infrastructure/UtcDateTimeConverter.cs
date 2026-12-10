using System.Text.Json;
using System.Text.Json.Serialization;

namespace HealthcareClaims.Api.Infrastructure;

/// <summary>
/// Writes every <see cref="DateTime"/> as UTC, with a trailing "Z".
/// </summary>
/// <remarks>
/// The database stores timestamps in UTC (SYSUTCDATETIME defaults), but SqlClient
/// reads datetime2 back with <see cref="DateTimeKind.Unspecified"/>. Serialized as is,
/// "2026-12-10T19:15:52" has no offset, and a browser parses it as local time, so a
/// page that shows the time in UTC would be off by the browser's offset.
/// Dates without a time are <see cref="DateOnly"/> and are not affected.
/// </remarks>
public sealed class UtcDateTimeConverter : JsonConverter<DateTime>
{
    public override DateTime Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        AsUtc(reader.GetDateTime());

    public override void Write(Utf8JsonWriter writer, DateTime value, JsonSerializerOptions options) =>
        writer.WriteStringValue(AsUtc(value));

    internal static DateTime AsUtc(DateTime value) => value.Kind switch
    {
        DateTimeKind.Utc => value,
        DateTimeKind.Local => value.ToUniversalTime(),
        _ => DateTime.SpecifyKind(value, DateTimeKind.Utc),
    };
}
