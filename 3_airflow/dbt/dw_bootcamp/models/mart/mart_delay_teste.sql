with kpis as (
    select * from {{ ref('mart_monthly_kpis') }}
)

select
    year,
    month,
    month_id,
    flights,
    delayed_15m,
    pct_delayed_15m
from kpis
