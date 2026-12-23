-- unique_key: an event that arrives twice updates its row instead of adding one
{{ config(unique_key="event_id") }}

select
    record_content:event_id::string as event_id,
    record_content:event_type::string as event_type,
    record_content:event_time::timestamp_tz as event_time,
    record_content:shipment_id::string as shipment_id,
    record_content:order_id::number as order_id,
    record_content:carrier::string as carrier,
    record_content:province::string as province,
    record_content:estimated_delivery::timestamp_tz as estimated_delivery_at,
    to_timestamp_ntz(record_metadata:SnowflakeConnectorPushTime::number, 3) as loaded_at
from {{ source('raw', 'shipments') }}
{{ new_events_only() }}
