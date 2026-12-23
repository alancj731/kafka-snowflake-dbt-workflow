-- One row per order, with where it stands now.
with orders as (
    select * from {{ ref('stg_orders') }} where event_type = 'order_created'
),

cancellations as (
    select order_id, event_time as cancelled_at, cancel_reason
    from {{ ref('stg_orders') }}
    where event_type = 'order_cancelled'
),

payments as (
    select
        order_id,
        count(*) as payment_attempts,
        min(case when event_type = 'payment_succeeded' then event_time end) as paid_at
    from {{ ref('stg_payments') }}
    group by order_id
),

shipments as (
    select
        order_id,
        min(case when event_type = 'shipment_created' then event_time end) as shipped_at,
        min(case when event_type = 'shipment_delivered' then event_time end) as delivered_at
    from {{ ref('stg_shipments') }}
    group by order_id
)

select
    orders.order_id,
    orders.customer_id,
    orders.product_id,
    orders.event_time as ordered_at,
    convert_timezone('{{ var("business_timezone") }}', orders.event_time)::date as order_date,
    orders.channel,
    orders.province,
    orders.quantity,
    orders.unit_price,
    orders.quantity * orders.unit_price as order_amount,
    orders.currency,
    case
        when cancellations.cancelled_at is not null then 'cancelled'
        when shipments.delivered_at is not null then 'delivered'
        when shipments.shipped_at is not null then 'shipped'
        when payments.paid_at is not null then 'paid'
        else 'awaiting_payment'
    end as order_status,
    coalesce(payments.payment_attempts, 0) as payment_attempts,
    payments.paid_at,
    shipments.shipped_at,
    shipments.delivered_at,
    cancellations.cancelled_at,
    cancellations.cancel_reason
from orders
left join cancellations on orders.order_id = cancellations.order_id
left join payments on orders.order_id = payments.order_id
left join shipments on orders.order_id = shipments.order_id
