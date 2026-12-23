-- The daily sales report must add up to the orders it was built from.
with report as (select sum(revenue) as revenue from {{ ref('mart_daily_sales') }}),

orders as (
    select sum(order_amount) as revenue from {{ ref('fct_orders') }} where order_status <> 'cancelled'
)

select report.revenue as report_revenue, orders.revenue as orders_revenue
from report cross join orders
where report.revenue <> orders.revenue
