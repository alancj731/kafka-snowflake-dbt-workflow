-- One row per carrier and province. Late rate and delivery time cover delivered shipments only.
select
    carrier,
    province,
    count(*) as shipments,
    count(delivered_at) as delivered_shipments,
    count_if(is_late) as late_shipments,
    round(count_if(is_late) / nullif(count(delivered_at), 0), 4) as late_rate,
    round(avg(days_to_deliver), 2) as average_days_to_deliver
from {{ ref('fct_shipments') }}
group by carrier, province
