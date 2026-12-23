-- unique_key: an event that arrives twice updates its row instead of adding one
{{ config(unique_key="event_id") }}

select
    record_content:event_id::string as event_id,
    record_content:event_type::string as event_type,
    record_content:event_time::timestamp_tz as event_time,
    record_content:payment_id::string as payment_id,
    record_content:order_id::number as order_id,
    record_content:customer_id::number as customer_id,
    record_content:attempt::number as attempt,
    record_content:method::string as method,
    record_content:amount::number(10, 2) as amount,
    record_content:currency::string as currency,
    record_content:failure_reason::string as failure_reason,
    to_timestamp_ntz(record_metadata:SnowflakeConnectorPushTime::number, 3) as loaded_at
from {{ source('raw', 'payments') }}
{{ new_events_only() }}
