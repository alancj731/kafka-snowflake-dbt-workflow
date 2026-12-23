-- A successful payment must be for exactly the order's amount. Returns the orders where it isn't.
select orders.order_id, orders.order_amount, payments.amount
from {{ ref('fct_orders') }} as orders
inner join {{ ref('fct_payments') }} as payments on orders.order_id = payments.order_id
where payments.is_successful and payments.amount <> orders.order_amount
