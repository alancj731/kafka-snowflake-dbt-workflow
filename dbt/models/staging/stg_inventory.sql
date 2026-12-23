-- unique_key: an event that arrives twice updates its row instead of adding one
{{ config(unique_key="event_id") }}

select
    record_content:event_id::string as event_id,
    record_content:event_type::string as event_type,
    record_content:event_time::timestamp_tz as event_time,
    record_content:product_id::number as product_id,
    record_content:quantity_change::number as quantity_change,
    record_content:order_id::number as order_id,
    to_timestamp_ntz(record_metadata:SnowflakeConnectorPushTime::number, 3) as loaded_at
from {{ source('raw', 'inventory') }}
{{ new_events_only() }}
