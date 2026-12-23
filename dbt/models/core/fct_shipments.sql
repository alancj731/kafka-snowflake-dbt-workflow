-- One row per shipment.
with shipments as (
    select
        shipment_id,
        order_id,
        carrier,
        province,
        estimated_delivery_at,
        min(case when event_type = 'shipment_created' then event_time end) as shipped_at,
        min(case when event_type = 'shipment_delivered' then event_time end) as delivered_at,
        max(case when event_type = 'shipment_delayed' then 1 else 0 end) = 1 as had_delay_notice
    from {{ ref('stg_shipments') }}
    group by shipment_id, order_id, carrier, province, estimated_delivery_at
)

select
    *,
    convert_timezone('{{ var("business_timezone") }}', shipped_at)::date as shipped_date,
    delivered_at > estimated_delivery_at as is_late,   -- empty until it is delivered
    round(datediff(minute, shipped_at, delivered_at) / 1440, 2) as days_to_deliver
from shipments
