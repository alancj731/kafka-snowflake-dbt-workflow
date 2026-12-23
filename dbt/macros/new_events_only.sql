{#
  Shared ending of every staging model.
  - On incremental runs, read only events loaded since the last run. The extra hour covers events that were still
    being written at that time; reading some twice is harmless. It goes by load time, not send time, so nothing is
    missed when Kafka Connect was stopped for a while and catches up later.
  - Keep one row per event_id, because the same event can be sent more than once.
#}
{% macro new_events_only() -%}
    {% if is_incremental() -%}
    where to_timestamp_ntz(record_metadata:SnowflakeConnectorPushTime::number, 3)
        >= (select dateadd(hour, -1, coalesce(max(loaded_at), '1970-01-01'::timestamp_ntz)) from {{ this }})
    {% endif -%}
    qualify row_number() over (
        partition by record_content:event_id::string
        order by record_metadata:SnowflakeConnectorPushTime::number
    ) = 1
{%- endmacro %}
