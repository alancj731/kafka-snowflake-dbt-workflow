select product_id, stock_date
from {{ ref('fct_inventory') }}
group by product_id, stock_date
having count(*) > 1
