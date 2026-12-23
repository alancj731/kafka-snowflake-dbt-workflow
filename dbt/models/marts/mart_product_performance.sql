-- One row per product: what it sells and what is left in stock.
with sales as (
    select
        product_id,
        count(*) as total_orders,
        count_if(order_status = 'cancelled') as cancelled_orders,
        sum(case when order_status <> 'cancelled' then quantity else 0 end) as units_sold,
        sum(case when order_status <> 'cancelled' then order_amount else 0 end) as revenue
    from {{ ref('fct_orders') }}
    group by product_id
),

stock as (
    select product_id, stock_on_hand
    from {{ ref('fct_inventory') }}
    qualify row_number() over (partition by product_id order by stock_date desc) = 1
)

select
    products.product_id,
    products.product_name,
    products.category,
    products.list_price,
    coalesce(sales.total_orders, 0) as total_orders,
    coalesce(sales.cancelled_orders, 0) as cancelled_orders,
    coalesce(sales.units_sold, 0) as units_sold,
    coalesce(sales.revenue, 0) as revenue,
    rank() over (order by coalesce(sales.revenue, 0) desc) as revenue_rank,
    rank() over (partition by products.category order by coalesce(sales.revenue, 0) desc) as revenue_rank_in_category,
    stock.stock_on_hand
from {{ ref('dim_products') }} as products
left join sales on products.product_id = sales.product_id
left join stock on products.product_id = stock.product_id
