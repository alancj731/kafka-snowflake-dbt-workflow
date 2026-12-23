-- Sales per day. Revenue leaves out cancelled orders. The current day is incomplete.
with orders as (
    select
        order_date,
        count(*) as total_orders,
        count_if(order_status = 'cancelled') as cancelled_orders,
        count(distinct customer_id) as customers,
        sum(case when order_status <> 'cancelled' then quantity else 0 end) as units_sold,
        sum(case when order_status <> 'cancelled' then order_amount else 0 end) as revenue
    from {{ ref('fct_orders') }}
    group by order_date
),

payments as (
    select
        payment_date,
        count(*) as payment_attempts,
        count_if(is_successful) as successful_payments
    from {{ ref('fct_payments') }}
    group by payment_date
)

select
    orders.order_date as sales_date,
    orders.total_orders,
    orders.cancelled_orders,
    orders.customers,
    orders.units_sold,
    orders.revenue,
    round(orders.revenue / nullif(orders.total_orders - orders.cancelled_orders, 0), 2) as average_order_value,
    round(avg(orders.revenue) over (
        order by orders.order_date rows between 6 preceding and current row
    ), 2) as revenue_7_day_average,
    round(payments.successful_payments / nullif(payments.payment_attempts, 0), 4) as payment_success_rate
from orders
left join payments on orders.order_date = payments.payment_date
