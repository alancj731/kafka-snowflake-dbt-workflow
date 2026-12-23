using System.Text.Json;
using System.Text.Json.Serialization;

namespace EventGenerator;

public static class Topics
{
    public const string Orders = "orders";
    public const string Payments = "payments";
    public const string Inventory = "inventory";
    public const string Shipments = "shipments";

    public static readonly string[] All = [Orders, Payments, Inventory, Shipments];
}

/// <summary>
/// Fields every event carries. <c>EventId</c> is deterministic: re-sending a window re-sends the same ids,
/// so consumers can de-duplicate on it.
/// </summary>
public abstract record StoreEvent(
    [property: JsonPropertyOrder(-3)] string EventId,
    [property: JsonPropertyOrder(-2)] string EventType,
    [property: JsonPropertyOrder(-1)] DateTime EventTime)
{
    // Topic and Key are internal so they stay out of the JSON.
    internal abstract string Topic { get; }

    /// <summary>Kafka message key. Events with the same key keep their order (same partition).</summary>
    internal abstract string Key { get; }

    public string ToJson() => JsonSerializer.Serialize(this, GetType(), EventJson.Default);
}

/// <summary>order_created, order_cancelled</summary>
public sealed record OrderEvent(
    string EventId, string EventType, DateTime EventTime,
    long OrderId, int CustomerId, int ProductId, int Quantity, decimal UnitPrice, string Currency,
    string Channel, string Province, string? CancelReason = null)
    : StoreEvent(EventId, EventType, EventTime)
{
    internal override string Topic => Topics.Orders;
    internal override string Key => OrderId.ToString();
}

/// <summary>payment_succeeded, payment_failed</summary>
public sealed record PaymentEvent(
    string EventId, string EventType, DateTime EventTime,
    string PaymentId, long OrderId, int CustomerId, int Attempt, string Method, decimal Amount, string Currency,
    string? FailureReason = null)
    : StoreEvent(EventId, EventType, EventTime)
{
    internal override string Topic => Topics.Payments;
    internal override string Key => OrderId.ToString();
}

/// <summary>
/// stock_initialized, stock_reserved, stock_released, stock_restocked.
/// Stock on hand = running sum of <c>QuantityChange</c> per product.
/// </summary>
public sealed record InventoryEvent(
    string EventId, string EventType, DateTime EventTime,
    int ProductId, int QuantityChange, long? OrderId = null)
    : StoreEvent(EventId, EventType, EventTime)
{
    internal override string Topic => Topics.Inventory;
    internal override string Key => ProductId.ToString();
}

/// <summary>shipment_created, shipment_delayed, shipment_delivered</summary>
public sealed record ShipmentEvent(
    string EventId, string EventType, DateTime EventTime,
    string ShipmentId, long OrderId, string Carrier, string Province, DateTime EstimatedDelivery)
    : StoreEvent(EventId, EventType, EventTime)
{
    internal override string Topic => Topics.Shipments;
    internal override string Key => OrderId.ToString();
}

[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull)]
[JsonSerializable(typeof(OrderEvent))]
[JsonSerializable(typeof(PaymentEvent))]
[JsonSerializable(typeof(InventoryEvent))]
[JsonSerializable(typeof(ShipmentEvent))]
internal sealed partial class EventJson : JsonSerializerContext;
