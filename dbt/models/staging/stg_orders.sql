-- unique_key: an event that arrives twice updates its row instead of adding one
{{ config(unique_key="event_id") }}

select
    record_content:event_id::string as event_id,
    record_content:event_type::string as event_type,
    record_content:event_time::timestamp_tz as event_time,
    record_content:order_id::number as order_id,
    record_content:customer_id::number as customer_id,
    record_content:product_id::number as product_id,
    record_content:quantity::number as quantity,
    record_content:unit_price::number(10, 2) as unit_price,
    record_content:currency::string as currency,
    record_content:channel::string as channel,
    record_content:province::string as province,
    record_content:cancel_reason::string as cancel_reason,
    to_timestamp_ntz(record_metadata:SnowflakeConnectorPushTime::number, 3) as loaded_at
from {{ source('raw', 'orders') }}
{{ new_events_only() }}
