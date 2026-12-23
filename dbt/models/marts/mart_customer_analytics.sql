-- One row per customer: how much and how recently they buy.
with orders as (
    select
        customer_id,
        count(*) as total_orders,
        count_if(order_status = 'cancelled') as cancelled_orders,
        sum(case when order_status <> 'cancelled' then order_amount else 0 end) as lifetime_revenue,
        max(order_date) as last_order_date
    from {{ ref('fct_orders') }}
    group by customer_id
)

select
    customers.customer_id,
    customers.province,
    customers.first_order_channel,
    customers.first_order_date,
    orders.last_order_date,
    orders.total_orders,
    orders.cancelled_orders,
    orders.lifetime_revenue,
    round(orders.lifetime_revenue / nullif(orders.total_orders - orders.cancelled_orders, 0), 2) as average_order_value,
    ntile(4) over (order by orders.lifetime_revenue desc, customers.customer_id) as revenue_quartile,   -- 1 = top 25%
    case
        when orders.total_orders = 1 then 'one_time'
        when orders.total_orders < 10 then 'returning'
        else 'loyal'
    end as customer_segment
from {{ ref('dim_customers') }} as customers
inner join orders on customers.customer_id = orders.customer_id
