-- One row per payment attempt.
select
    payment_id,
    order_id,
    customer_id,
    attempt,
    event_time as attempted_at,
    convert_timezone('{{ var("business_timezone") }}', event_time)::date as payment_date,
    method,
    amount,
    currency,
    event_type = 'payment_succeeded' as is_successful,
    failure_reason
from {{ ref('stg_payments') }}
