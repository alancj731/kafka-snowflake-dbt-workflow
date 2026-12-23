namespace EventGenerator.Simulation;

/// <summary>
/// SplitMix64. Used instead of <see cref="Random"/> because the simulation must replay identically on every
/// run, and .NET does not promise that a seeded <see cref="Random"/> gives the same sequence across versions.
/// </summary>
public sealed class DeterministicRandom
{
    private ulong _state;

    /// <param name="keys">Together identify the thing being simulated, e.g. (seed, order id).</param>
    public DeterministicRandom(params ReadOnlySpan<long> keys)
    {
        foreach (var key in keys)
        {
            _state ^= (ulong)key;
            _state = NextUInt64();
        }
    }

    private ulong NextUInt64()
    {
        var z = _state += 0x9E3779B97F4A7C15;
        z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9;
        z = (z ^ (z >> 27)) * 0x94D049BB133111EB;
        return z ^ (z >> 31);
    }

    /// <summary>Uniform in [0, 1).</summary>
    public double NextDouble() => (NextUInt64() >> 11) * (1.0 / (1UL << 53));

    public bool Chance(double probability) => NextDouble() < probability;

    /// <summary>Uniform duration in [min, max), truncated to whole milliseconds.</summary>
    public TimeSpan Between(TimeSpan min, TimeSpan max) =>
        TimeSpan.FromMilliseconds((long)(min + (max - min) * NextDouble()).TotalMilliseconds);

    public T Pick<T>(IReadOnlyList<(T Item, double Weight)> choices)
    {
        var target = NextDouble() * choices.Sum(c => c.Weight);
        foreach (var (item, weight) in choices)
        {
            target -= weight;
            if (target < 0) return item;
        }
        return choices[^1].Item;
    }

    /// <summary>Poisson-distributed count (Knuth's method; fine for the small means used here).</summary>
    public int Poisson(double mean)
    {
        var limit = Math.Exp(-mean);
        var count = 0;
        for (var p = NextDouble(); p > limit; p *= NextDouble()) count++;
        return count;
    }
}
