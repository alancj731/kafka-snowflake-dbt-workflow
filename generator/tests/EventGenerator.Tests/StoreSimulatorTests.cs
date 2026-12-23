using EventGenerator.Simulation;
using Xunit;

namespace EventGenerator.Tests;

public class StoreSimulatorTests
{
    private static readonly DateTime Start = new(2026, 12, 1, 0, 0, 0, DateTimeKind.Utc);
    private static readonly SimulationSettings Settings = new(Start, OrdersPerMinute: 2, Seed: 42);

    // 30 days in one call: what the scheduled windows must add up to.
    private static readonly List<StoreEvent> Month = new StoreSimulator(Settings).Generate(Start, Start.AddDays(30));

    [Fact]
    public void Ten_minute_windows_join_up_without_gaps_or_duplicates()
    {
        // Day 20 is late enough for shipments of orders from every day of the lifetime look-back.
        var (dayStart, dayEnd) = (Start.AddDays(20), Start.AddDays(21));
        var windows = Enumerable.Range(0, 24 * 6)
            .AsParallel().AsOrdered() // like separate Cloud Run executions: no state is shared
            .Select(i => dayStart.AddMinutes(10 * i))
            .SelectMany(from => new StoreSimulator(Settings).Generate(from, from.AddMinutes(10)))
            .Select(e => e.ToJson())
            .ToList();

        var expected = Month.Where(e => e.EventTime >= dayStart && e.EventTime < dayEnd).Select(e => e.ToJson());

        Assert.Equal(expected, windows);
    }

    [Fact]
    public void Event_ids_are_unique() =>
        Assert.Equal(Month.Count, Month.Select(e => e.EventId).Distinct().Count());

    [Fact]
    public void Nothing_happens_before_the_store_opens() =>
        Assert.Empty(new StoreSimulator(Settings).Generate(Start.AddDays(-5), Start));

    [Fact]
    public void Volume_matches_the_requested_rate()
    {
        // Four whole weeks, because weekends are busier.
        var fourWeeks = TimeSpan.FromDays(28);
        var orders = Month.Count(e => e.EventType == "order_created" && e.EventTime < Start + fourWeeks);
        var perMinute = orders / fourWeeks.TotalMinutes;
        Assert.InRange(perMinute, 1.9, 2.1);
    }

    [Fact]
    public void Every_order_follows_a_valid_life_cycle()
    {
        var shipments = Month.OfType<ShipmentEvent>().ToLookup(e => e.OrderId);
        var payments = Month.OfType<PaymentEvent>().ToLookup(e => e.OrderId);
        var orders = Month.OfType<OrderEvent>().GroupBy(e => e.OrderId).ToList();

        // No payment or shipment without its order.
        var orderIds = orders.Select(o => o.Key).ToHashSet();
        Assert.All(payments, p => Assert.Contains(p.Key, orderIds));
        Assert.All(shipments, s => Assert.Contains(s.Key, orderIds));

        // Orders old enough to have finished by the end of the month.
        var finished = orders.Where(o => o.First().EventTime < Start.AddDays(30) - StoreSimulator.MaxOrderLifetime);
        foreach (var order in finished)
        {
            var created = order.First();
            Assert.Equal("order_created", created.EventType);

            var lastPayment = payments[order.Key].Last();
            Assert.True(lastPayment.EventTime > created.EventTime);
            Assert.Equal(created.Quantity * created.UnitPrice, lastPayment.Amount);

            var steps = shipments[order.Key].Select(s => s.EventType).ToList();
            if (lastPayment.EventType == "payment_succeeded")
            {
                Assert.Single(order);
                Assert.True(shipments[order.Key].First().EventTime > lastPayment.EventTime);
                Assert.Equal("shipment_created", steps[0]);
                Assert.Equal("shipment_delivered", steps[^1]);
            }
            else
            {
                Assert.Equal("order_cancelled", order.Last().EventType);
                Assert.Empty(steps);
            }
        }
    }

    [Fact]
    public void Stock_never_goes_negative()
    {
        foreach (var product in Month.OfType<InventoryEvent>().GroupBy(e => e.ProductId))
        {
            var onHand = 0;
            foreach (var change in product)
            {
                onHand += change.QuantityChange;
                Assert.True(onHand >= 0, $"product {product.Key} fell to {onHand} at {change.EventTime:u}");
            }
        }
    }

    [Fact]
    public void Json_uses_the_field_names_the_warehouse_expects()
    {
        var order = new OrderEvent(
            "evt_1_order_created", "order_created", new DateTime(2026, 12, 18, 10, 30, 0, DateTimeKind.Utc),
            1, 501, 2001, 2, 49.99m, "CAD", "web", "MB");

        Assert.Equal(
            """{"event_id":"evt_1_order_created","event_type":"order_created","event_time":"2026-12-18T10:30:00Z","order_id":1,"customer_id":501,"product_id":2001,"quantity":2,"unit_price":49.99,"currency":"CAD","channel":"web","province":"MB"}""",
            order.ToJson());
    }
}
