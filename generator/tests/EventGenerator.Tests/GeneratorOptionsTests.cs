using Xunit;

namespace EventGenerator.Tests;

public class GeneratorOptionsTests
{
    private static readonly DateTime Now = new(2026, 12, 22, 12, 3, 7, DateTimeKind.Utc);

    private static GeneratorOptions Parse(string[] args, params (string Name, string Value)[] env)
    {
        var variables = env.Append(("SIMULATION_START", "2026-12-01T00:00:00Z"))
            .DistinctBy(v => v.Item1).ToDictionary(v => v.Item1, v => v.Item2);
        return GeneratorOptions.Parse(args, variables.GetValueOrDefault, Now);
    }

    [Fact]
    public void Default_is_the_last_complete_window()
    {
        var options = Parse([]);
        Assert.Equal(new DateTime(2026, 12, 22, 11, 50, 0, DateTimeKind.Utc), options.From);
        Assert.Equal(new DateTime(2026, 12, 22, 12, 0, 0, DateTimeKind.Utc), options.To);
    }

    [Fact]
    public void Backfill_runs_to_the_last_complete_window_and_reads_times_as_utc()
    {
        var options = Parse(["--from", "2026-12-01T00:00:00"]);
        Assert.Equal(new DateTime(2026, 12, 1, 0, 0, 0, DateTimeKind.Utc), options.From);
        Assert.Equal(DateTimeKind.Utc, options.From.Kind);
        Assert.Equal(new DateTime(2026, 12, 22, 12, 0, 0, DateTimeKind.Utc), options.To);
    }

    [Theory]
    [InlineData("--nope")]
    [InlineData("--from")]
    [InlineData("--from", "yesterday-ish")]
    [InlineData("--to", "2026-12-02T00:00:00Z")]
    [InlineData("--from", "2026-12-02T00:00:00Z", "--to", "2026-12-01T00:00:00Z")]
    [InlineData("--from", "2026-12-02T00:00:00Z", "--to", "2027-01-01T00:00:00Z")]
    public void Bad_arguments_are_rejected(params string[] args) =>
        Assert.Throws<ArgumentException>(() => Parse(args));

    [Theory]
    [InlineData("SIMULATION_START", "")]
    [InlineData("SIMULATION_START", "2026-12-01T00:00:30Z")]
    [InlineData("ORDERS_PER_MINUTE", "500")]
    [InlineData("WINDOW_MINUTES", "0")]
    [InlineData("KAFKA_API_KEY", "key-without-secret")]
    [InlineData("KAFKA_CLIENT_CERT", "certificate-without-key-and-ca")]
    public void Bad_settings_are_rejected(string name, string value) =>
        Assert.Throws<ArgumentException>(() => Parse([], (name, value)));

    [Fact]
    public void Api_key_and_certificate_cannot_be_combined() =>
        Assert.Throws<ArgumentException>(() => Parse([],
            ("KAFKA_API_KEY", "k"), ("KAFKA_API_SECRET", "s"),
            ("KAFKA_CA_CERT", "ca"), ("KAFKA_CLIENT_CERT", "cert"), ("KAFKA_CLIENT_KEY", "key")));
}
