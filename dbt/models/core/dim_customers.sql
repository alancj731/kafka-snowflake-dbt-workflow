-- The store has no customer list, so a customer is whoever placed an order.
select
    customer_id,
    province,
    channel as first_order_channel,
    event_time as first_order_at,
    convert_timezone('{{ var("business_timezone") }}', event_time)::date as first_order_date
from {{ ref('stg_orders') }}
where event_type = 'order_created'
qualify row_number() over (partition by customer_id order by event_time, order_id) = 1
