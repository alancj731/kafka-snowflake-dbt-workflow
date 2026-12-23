namespace EventGenerator.Simulation;

/// <param name="Start">The store's opening moment: no order exists before it.</param>
/// <param name="OrdersPerMinute">Average over a week; the actual rate follows the time of day.</param>
public sealed record SimulationSettings(DateTime Start, double OrdersPerMinute, long Seed);

/// <summary>
/// Simulates the store as a pure function of time: <see cref="Generate"/> returns the events that happen in
/// [from, to), and nothing is remembered between calls.
/// <para>
/// Each order's whole life (payment, shipping, delivery) is derived from its id. To know what happens in a
/// window, the simulator re-creates the orders placed up to <see cref="MaxOrderLifetime"/> earlier and keeps
/// the events that fall inside the window. So consecutive windows join up with no gaps or duplicates, and
/// re-running a window gives exactly the same events.
/// </para>
/// </summary>
public sealed class StoreSimulator(SimulationSettings settings)
{
    /// <summary>Order ids count minutes from here. Changing it changes every id.</summary>
    public static readonly DateTime Epoch = new(2025, 1, 1, 0, 0, 0, DateTimeKind.Utc);

    /// <summary>Upper bound on the time from order_created to an order's last event.</summary>
    public static readonly TimeSpan MaxOrderLifetime = TimeSpan.FromDays(10);

    /// <summary>Upper bound on the time from order_created to an order's last stock change.</summary>
    private static readonly TimeSpan MaxStockChangeDelay = TimeSpan.FromHours(1);

    public const double MaxOrdersPerMinute = 20;

    private const int OrderIdsPerMinute = 100;
    private const int FirstCustomerId = 501;
    private const int CustomerCount = 5000;
    private const string Currency = "CAD";
    private static readonly TimeSpan RestockTimeUtc = TimeSpan.FromHours(10);

    // Relative demand per UTC hour: busiest in the North American evening (00-03 UTC), quiet overnight.
    private static readonly double[] HourlyDemand =
    [
        1.9, 2.0, 1.8, 1.4, 1.0, 0.6, 0.35, 0.2, 0.15, 0.15, 0.2, 0.35,
        0.55, 0.8, 0.95, 1.05, 1.15, 1.25, 1.25, 1.15, 1.1, 1.15, 1.35, 1.65,
    ];
    private const double WeekendDemand = 1.25;
    private static readonly double AverageDemand = HourlyDemand.Average() * (5 + 2 * WeekendDemand) / 7;

    private static readonly (Product, double)[] Products =
        [.. Catalog.Products.Select(p => (p, p.Popularity))];
    private static readonly (int, double)[] Quantities = [(1, 70), (2, 20), (3, 7), (4, 3)];
    private static readonly (string, double)[] Channels = [("web", 50), ("mobile_app", 42), ("phone", 8)];
    private static readonly (string, double)[] PaymentMethods =
        [("credit_card", 62), ("debit", 18), ("paypal", 14), ("gift_card", 6)];
    private static readonly (string, double)[] PaymentFailures =
        [("insufficient_funds", 45), ("card_declined", 35), ("fraud_suspected", 8), ("gateway_timeout", 12)];
    private static readonly (string, double)[] Provinces =
    [
        ("ON", 39), ("QC", 22), ("BC", 14), ("AB", 12), ("MB", 4), ("SK", 3), ("NS", 3), ("NB", 2), ("NL", 1),
    ];
    // Carriers differ in reliability on purpose, so the shipping mart has something to find.
    private static readonly ((string Name, double LateRate), double)[] Carriers =
        [(("Canada Post", 0.12), 45), (("Purolator", 0.06), 25), (("UPS", 0.05), 18), (("FedEx", 0.18), 12)];

    /// <summary>All events with from &lt;= event_time &lt; to, in time order.</summary>
    public List<StoreEvent> Generate(DateTime from, DateTime to)
    {
        var events = OpeningStock(from, to)
            .Concat(OrderEvents(from, to, MaxOrderLifetime))
            .Concat(Restocks(from, to))
            .ToList();
        events.Sort((a, b) =>
        {
            var byTime = a.EventTime.CompareTo(b.EventTime);
            return byTime != 0 ? byTime : string.CompareOrdinal(a.EventId, b.EventId);
        });
        return events;
    }

    /// <param name="lookBack">How long before the window an order can start and still matter to the caller.</param>
    private IEnumerable<StoreEvent> OrderEvents(DateTime from, DateTime to, TimeSpan lookBack)
    {
        var earliest = from - lookBack;
        if (earliest < settings.Start) earliest = settings.Start;

        for (var minute = MinuteIndex(earliest); Epoch.AddMinutes(minute) < to; minute++)
        {
            var minuteStart = Epoch.AddMinutes(minute);
            var random = new DeterministicRandom(settings.Seed, minute);
            var orders = Math.Min(random.Poisson(OrderRate(minuteStart)), OrderIdsPerMinute);
            for (var i = 0; i < orders; i++)
            {
                foreach (var e in OrderLife(minute * OrderIdsPerMinute + i, minuteStart))
                {
                    if (e.EventTime >= from && e.EventTime < to) yield return e;
                }
            }
        }
    }

    /// <summary>Everything that will ever happen to one order.</summary>
    private IEnumerable<StoreEvent> OrderLife(long orderId, DateTime minuteStart)
    {
        var random = new DeterministicRandom(settings.Seed, orderId, 1);
        var createdAt = minuteStart + random.Between(TimeSpan.Zero, TimeSpan.FromMinutes(1));

        // Squaring skews the choice towards low ids: a few loyal customers, many occasional ones.
        var customerId = FirstCustomerId + (int)(CustomerCount * Math.Pow(random.NextDouble(), 2));
        var province = new DeterministicRandom(settings.Seed, customerId, 2).Pick(Provinces);
        var product = random.Pick(Products);
        var quantity = random.Pick(Quantities);
        var unitPrice = random.Chance(0.15) ? Math.Round(product.UnitPrice * 0.9m, 2) : product.UnitPrice;

        var order = new OrderEvent(
            $"evt_{orderId}_order_created", "order_created", createdAt,
            orderId, customerId, product.Id, quantity, unitPrice, Currency, random.Pick(Channels), province);
        yield return order;
        yield return new InventoryEvent(
            $"evt_{orderId}_stock_reserved", "stock_reserved", createdAt, product.Id, -quantity, orderId);

        // Payment: one try, then one retry.
        var method = random.Pick(PaymentMethods);
        var paymentAt = createdAt + random.Between(TimeSpan.FromSeconds(2), TimeSpan.FromSeconds(90));
        var paid = false;
        for (var attempt = 1; attempt <= 2 && !paid; attempt++)
        {
            if (attempt > 1) paymentAt += random.Between(TimeSpan.FromMinutes(1), TimeSpan.FromMinutes(15));
            paid = random.Chance(attempt == 1 ? 0.92 : 0.6);
            var type = paid ? "payment_succeeded" : "payment_failed";
            yield return new PaymentEvent(
                $"evt_{orderId}_payment_{attempt}", type, paymentAt,
                $"pay_{orderId}_{attempt}", orderId, customerId, attempt, method, quantity * unitPrice, Currency,
                paid ? null : random.Pick(PaymentFailures));
        }

        if (!paid)
        {
            var cancelledAt = paymentAt + TimeSpan.FromSeconds(5);
            yield return order with
            {
                EventId = $"evt_{orderId}_order_cancelled", EventType = "order_cancelled", EventTime = cancelledAt,
                CancelReason = "payment_failed",
            };
            yield return new InventoryEvent(
                $"evt_{orderId}_stock_released", "stock_released", cancelledAt, product.Id, quantity, orderId);
            yield break;
        }

        // Shipping.
        var carrier = random.Pick(Carriers);
        var shippedAt = paymentAt + random.Between(TimeSpan.FromHours(2), TimeSpan.FromHours(30));
        var estimated = shippedAt + random.Between(TimeSpan.FromDays(2), TimeSpan.FromDays(5));
        var late = random.Chance(carrier.LateRate);
        var deliveredAt = late
            ? estimated + random.Between(TimeSpan.FromHours(6), TimeSpan.FromDays(3))
            : estimated - random.Between(TimeSpan.Zero, TimeSpan.FromDays(1));

        var shipment = new ShipmentEvent(
            $"evt_{orderId}_shipment_created", "shipment_created", shippedAt,
            $"shp_{orderId}", orderId, carrier.Name, province, estimated);
        yield return shipment;
        if (late)
        {
            yield return shipment with
            {
                EventId = $"evt_{orderId}_shipment_delayed", EventType = "shipment_delayed",
                EventTime = estimated - TimeSpan.FromHours(4),
            };
        }
        yield return shipment with
        {
            EventId = $"evt_{orderId}_shipment_delivered", EventType = "shipment_delivered", EventTime = deliveredAt,
        };
    }

    /// <summary>About 2.5 average days of demand per product, on the store's first day.</summary>
    private IEnumerable<StoreEvent> OpeningStock(DateTime from, DateTime to)
    {
        if (settings.Start < from || settings.Start >= to) yield break;

        var unitsPerDay = settings.OrdersPerMinute * 24 * 60 * WeightedAverage(Quantities);
        var totalPopularity = Catalog.Products.Sum(p => p.Popularity);
        foreach (var product in Catalog.Products)
        {
            var units = 20 + (int)Math.Ceiling(2.5 * unitsPerDay * product.Popularity / totalPopularity);
            yield return new InventoryEvent(
                $"evt_{product.Id}_stock_initialized", "stock_initialized", settings.Start, product.Id, units);
        }
    }

    /// <summary>Once a day each product is topped up by what it sold since the previous restock.</summary>
    private IEnumerable<StoreEvent> Restocks(DateTime from, DateTime to)
    {
        for (var at = from.Date + RestockTimeUtc; at < to; at = at.AddDays(1))
        {
            if (at < from || at <= settings.Start) continue;

            var sold = OrderEvents(at.AddDays(-1), at, MaxStockChangeDelay)
                .OfType<InventoryEvent>()
                .GroupBy(e => e.ProductId, e => -e.QuantityChange);
            foreach (var product in sold)
            {
                var units = product.Sum();
                if (units <= 0) continue;
                yield return new InventoryEvent(
                    $"evt_{product.Key}_{at:yyyyMMdd}_stock_restocked", "stock_restocked", at, product.Key, units);
            }
        }
    }

    private double OrderRate(DateTime at)
    {
        var weekend = at.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday ? WeekendDemand : 1;
        return settings.OrdersPerMinute * HourlyDemand[at.Hour] * weekend / AverageDemand;
    }

    private static long MinuteIndex(DateTime at) => (long)Math.Floor((at - Epoch).TotalMinutes);

    private static double WeightedAverage((int Value, double Weight)[] choices) =>
        choices.Sum(c => c.Value * c.Weight) / choices.Sum(c => c.Weight);
}
