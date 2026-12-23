using System.Globalization;

namespace EventGenerator.Simulation;

public sealed record Product(int Id, string Name, string Category, decimal UnitPrice, double Popularity);

public static class Catalog
{
    public static readonly IReadOnlyList<Product> Products = Load();

    private static List<Product> Load()
    {
        using var stream = typeof(Catalog).Assembly.GetManifestResourceStream("products.csv")
            ?? throw new InvalidOperationException("Embedded products.csv is missing.");
        using var reader = new StreamReader(stream);

        return reader.ReadToEnd()
            .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Skip(1)
            .Select(line => line.Split(','))
            .Select(f => new Product(
                int.Parse(f[0], CultureInfo.InvariantCulture), f[1], f[2],
                decimal.Parse(f[3], CultureInfo.InvariantCulture),
                double.Parse(f[4], CultureInfo.InvariantCulture)))
            .ToList();
    }
}
