{# Use STAGING, CORE and MARTS exactly as written. dbt's default would create STAGING_CORE and so on. #}
{% macro generate_schema_name(custom_schema_name, node) -%}
    {{ (custom_schema_name or target.schema) | trim }}
{%- endmacro %}
