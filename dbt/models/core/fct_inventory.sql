-- One row per product and day with stock movements, and the stock left at the end of that day.
with daily as (
    select
        product_id,
        convert_timezone('{{ var("business_timezone") }}', event_time)::date as stock_date,
        sum(case when event_type = 'stock_reserved' then -quantity_change else 0 end) as units_reserved,
        sum(case when event_type = 'stock_released' then quantity_change else 0 end) as units_released,
        sum(case when event_type in ('stock_restocked', 'stock_initialized') then quantity_change else 0 end)
            as units_received,
        sum(quantity_change) as net_change
    from {{ ref('stg_inventory') }}
    group by product_id, stock_date
)

select
    product_id,
    stock_date,
    units_reserved,
    units_released,
    units_received,
    sum(net_change) over (
        partition by product_id order by stock_date
        rows between unbounded preceding and current row
    ) as stock_on_hand
from daily
