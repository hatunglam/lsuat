CREATE OR REPLACE PROCEDURE prc_calc_lb_cuvl235_adj_uat_v4(
    
    p_input_table             IN VARCHAR2,
    p_output_table            IN VARCHAR2 DEFAULT 'USER_ACT.LB_CUVL235',
    p_anniversary_year        IN PLS_INTEGER,
    p_lb_rate                 IN NUMBER DEFAULT 0.5,
    p_observation_start_date  IN DATE,
    p_observation_end_date    IN DATE
)
AUTHID DEFINER
IS
    l_input_table  VARCHAR2(261);
    l_output_table VARCHAR2(261);
    l_sql          CLOB;
    l_rows         PLS_INTEGER;
BEGIN
    IF p_input_table IS NULL THEN
        raise_application_error(
            -20001,
            'Input table is required'
        );
    END IF;

    IF p_output_table IS NULL THEN
        raise_application_error(
            -20002,
            'Output table is required'
        );
    END IF;

    IF p_anniversary_year IS NULL
       OR p_anniversary_year < 0
    THEN
        raise_application_error(
            -20003,
            'Invalid anniversary year'
        );
    END IF;

    IF p_lb_rate IS NULL
       OR p_lb_rate < 0
    THEN
        raise_application_error(
            -20004,
            'Invalid LB rate'
        );
    END IF;

    IF p_observation_start_date IS NULL
       OR p_observation_end_date IS NULL
    THEN
        raise_application_error(
            -20005,
            'Observation dates are required'
        );
    END IF;

    IF TRUNC(p_observation_start_date)
       > TRUNC(p_observation_end_date)
    THEN
        raise_application_error(
            -20006,
            'Observation start date must not be after observation end date'
        );
    END IF;

    /* Validate table names to prevent SQL injection. */
    l_input_table  := DBMS_ASSERT.SQL_OBJECT_NAME(p_input_table);
    l_output_table := DBMS_ASSERT.SQL_OBJECT_NAME(p_output_table);

    l_sql := '
MERGE INTO ' || l_output_table || ' t
USING (
    WITH params AS (
        SELECT
            :b_anniversary_year AS anniversary_year,
            TRUNC(:b_observation_start_date) AS observation_start_date,
            TRUNC(:b_observation_end_date) AS observation_end_date,
            :b_lb_rate AS lb_rate
        FROM dual
    ),

    contracts AS (
        SELECT /*+ materialize */
               a.ROWID AS rid,
               a.policy_code,
               a.policy_id,
               TRUNC(a.commencement_date) AS d1,
               ADD_MONTHS(
                   TRUNC(a.commencement_date),
                   p.anniversary_year * 12
               ) AS d2
        FROM ' || l_input_table || ' a
        CROSS JOIN params p
        WHERE a.policy_id IS NOT NULL
          AND a.commencement_date IS NOT NULL
          AND ADD_MONTHS(
                  TRUNC(a.commencement_date),
                  p.anniversary_year * 12
              ) - 1 BETWEEN
                  p.observation_start_date
                  AND p.observation_end_date
    ),

    /*
      Detect policy changes effective during the contract observation period.
      LB_DUE_DATE is D2 - 1, therefore VALIDATE_TIME < D2 includes LB_DUE_DATE.
    */
    reason_flags AS (
        SELECT c.rid,
               MAX(
                   CASE
                       WHEN pc.service_id = 194 THEN 1
                       ELSE 0
                   END
               ) AS has_reinstatement,
               MAX(
                   CASE
                       WHEN pc.service_id = 206 THEN 1
                       ELSE 0
                   END
               ) AS has_partial_withdrawal
        FROM contracts c
        JOIN ebao_ls.t_policy_change pc
          ON pc.policy_id = c.policy_id
         AND pc.service_id IN (194, 206)
         AND pc.policy_chg_status = 2
         AND pc.validate_time >= c.d1
         AND pc.validate_time < c.d2
        GROUP BY c.rid
    ),

    policy_bounds AS (
        SELECT policy_id,
               MAX(d2) AS max_d2
        FROM contracts
        GROUP BY policy_id
    ),

    price_daily AS (
        SELECT /*+ materialize */
               TRUNC(pricing_date) AS price_date,
               MAX(bid_price) AS price
        FROM ebao_ls.t_fund_price
        WHERE fund_code = ''UV02''
        GROUP BY TRUNC(pricing_date)
    ),

    price_prefix AS (
        SELECT price_date,
               SUM(price) OVER (
                   ORDER BY price_date
                   ROWS BETWEEN UNBOUNDED PRECEDING
                        AND CURRENT ROW
               ) AS cum_price,
               COUNT(*) OVER (
                   ORDER BY price_date
                   ROWS BETWEEN UNBOUNDED PRECEDING
                        AND CURRENT ROW
               ) AS cum_days
        FROM price_daily
    ),

    /* Get the original accumulated units from T_PAV_CHG_HIS. */
    raw_history_by_date AS (
        SELECT /*+ materialize */
               h.policy_id,
               TRUNC(h.unit_chge_date) AS unit_date,
               MAX(h.accum_units)
                   KEEP (
                       DENSE_RANK LAST ORDER BY h.list_id
                   ) AS accum_units
        FROM ebao_ls.t_pav_chg_his h
        JOIN policy_bounds p
          ON p.policy_id = h.policy_id
        WHERE h.account_code = ''UV02''
          AND h.unit_chge_date IS NOT NULL
          AND h.unit_chge_date < p.max_d2
        GROUP BY h.policy_id,
                 TRUNC(h.unit_chge_date)
    ),

    /* Get LB bonus units which must be excluded from the PAV calculation. */
    bonus_by_date AS (
        SELECT /*+ materialize */
               c.policy_id,
               TRUNC(b.price_effective_date) AS unit_date,
               SUM(NVL(b.transaction_unit, 0)) AS bonus_units
        FROM contracts c
        JOIN ebao_ls.t_bonus_chg_his b
          ON b.policy_id = c.policy_id
         AND b.bonus_type_name = ''LB Based on Average PAV''
         AND b.fund_code = ''UV02''
         AND b.inserted_by = 401
         AND b.valid = ''Y''
         AND b.price_effective_date >= c.d1
         AND b.price_effective_date < c.d2
        GROUP BY c.policy_id,
                 TRUNC(b.price_effective_date)
    ),

    /* Add bonus dates so a bonus is excluded even when no PAV history row exists on that date. */
    history_timeline AS (
        SELECT policy_id,
               unit_date
        FROM raw_history_by_date

        UNION

        SELECT policy_id,
               unit_date
        FROM bonus_by_date
    ),

    /* Mark raw history values on the combined timeline. */
    history_marked AS (
        SELECT t.policy_id,
               t.unit_date,
               h.accum_units AS raw_accum_units,
               NVL(b.bonus_units, 0) AS bonus_units
        FROM history_timeline t
        LEFT JOIN raw_history_by_date h
          ON h.policy_id = t.policy_id
         AND h.unit_date = t.unit_date
        LEFT JOIN bonus_by_date b
          ON b.policy_id = t.policy_id
         AND b.unit_date = t.unit_date
    ),

    /* Carry the latest raw accumulated units forward to every bonus date. */
    history_filled AS (
        SELECT policy_id,
               unit_date,
               LAST_VALUE(raw_accum_units IGNORE NULLS) OVER (
                   PARTITION BY policy_id
                   ORDER BY unit_date
                   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
               ) AS raw_accum_units,
               bonus_units
        FROM history_marked
    ),

    /* Remove all LB bonus units cumulatively from the bonus effective date onward. */
    history_by_date AS (
        SELECT policy_id,
               unit_date,
               NVL(raw_accum_units, 0)
               - SUM(bonus_units) OVER (
                     PARTITION BY policy_id
                     ORDER BY unit_date
                     ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
                 ) AS accum_units
        FROM history_filled
    ),

    /* Get the initial accumulated units at commencement date. */
    initial_units AS (
        SELECT c.rid,
               c.policy_id,
               c.d1,
               c.d2,
               NVL(
                   MAX(h.accum_units)
                       KEEP (
                           DENSE_RANK LAST ORDER BY h.unit_date
                       ),
                   0
               ) AS accum_units
        FROM contracts c
        LEFT JOIN history_by_date h
          ON h.policy_id = c.policy_id
         AND h.unit_date <= c.d1
        GROUP BY c.rid,
                 c.policy_id,
                 c.d1,
                 c.d2
    ),

    /* Create PAV base events from T_PAV_CHG_HIS. */
    pav_events AS (
        SELECT i.rid,
               i.policy_id,
               i.d1,
               i.d2,
               i.d1 AS event_date,
               i.accum_units
        FROM initial_units i

        UNION ALL

        SELECT i.rid,
               i.policy_id,
               i.d1,
               i.d2,
               h.unit_date AS event_date,
               h.accum_units
        FROM initial_units i
        JOIN history_by_date h
          ON h.policy_id = i.policy_id
         AND h.unit_date > i.d1
         AND h.unit_date < i.d2
    ),

    pav_segments0 AS (
        SELECT e.rid,
               e.d2,
               e.event_date AS start_date,
               e.accum_units,
               LEAD(e.event_date) OVER (
                   PARTITION BY e.rid
                   ORDER BY e.event_date
               ) AS next_date
        FROM pav_events e
    ),

    pav_segments AS (
        SELECT rid,
               start_date,
               LEAST(
                   NVL(next_date, d2),
                   d2
               ) AS end_date,
               accum_units
        FROM pav_segments0
        WHERE start_date < d2
    ),

    pav_totals AS (
        SELECT s.rid,
               SUM(
                   (
                       NVL(pe.cum_price, 0)
                       - NVL(ps.cum_price, 0)
                   ) * s.accum_units
               ) AS pav_sum,
               SUM(s.end_date - s.start_date) AS total_days,
               SUM(
                   NVL(pe.cum_days, 0)
                   - NVL(ps.cum_days, 0)
               ) AS priced_days
        FROM pav_segments s
        LEFT JOIN price_prefix pe
          ON pe.price_date = s.end_date - 1
        LEFT JOIN price_prefix ps
          ON ps.price_date = s.start_date - 1
        GROUP BY s.rid
    ),

    /*
      Aggregate transaction units by pricing effective date.

      DISTRi_TYPE 3 and 53 are treated as top-up transactions.
      DISTRi_TYPE 85 is treated as guarantee transactions.

      Transaction sign follows the business rule:
      BUY_SELL = 2 or TYPE_NAME = Clearing Misc Debt => negative;
      otherwise => positive.
    */
    transaction_by_date AS (
        SELECT /*+ materialize */
               c.rid,
               c.d1,
               c.d2,
               TRUNC(ft.pricing_effective_date) AS event_date,
               SUM(
                   CASE
                       WHEN ft.distri_type IN (''3'', ''53'')
                       THEN CASE
                                WHEN ft.buy_sell = 2
                                  OR cdt.type_name = ''Clearing Misc Debt''
                                THEN -NVL(ft.trans_units, 0)
                                ELSE  NVL(ft.trans_units, 0)
                            END
                       ELSE 0
                   END
               ) AS topup_units,
               SUM(
                   CASE
                       WHEN ft.distri_type = ''85''
                       THEN CASE
                                WHEN ft.buy_sell = 2
                                  OR cdt.type_name = ''Clearing Misc Debt''
                                THEN -NVL(ft.trans_units, 0)
                                ELSE  NVL(ft.trans_units, 0)
                            END
                       ELSE 0
                   END
               ) AS guarantee_units
        FROM ebao_ls.lb_fund_trans_stage_liam ft
        JOIN ebao_ls.t_capital_distri_type cdt
          ON cdt.distri_type = ft.distri_type
        JOIN contracts c
          ON c.policy_id = ft.policy_id
        WHERE ft.pricing_effective_date >= c.d1
          AND ft.pricing_effective_date < c.d2
          AND ft.distri_type IN (''3'', ''53'', ''85'')
        GROUP BY c.rid,
                 c.d1,
                 c.d2,
                 TRUNC(ft.pricing_effective_date)
    ),

    /* Create the adjustment event timeline. */
    adjustment_events_raw AS (
        SELECT c.rid,
               c.d1,
               c.d2,
               c.d1 AS event_date,
               0 AS topup_units,
               0 AS guarantee_units
        FROM contracts c

        UNION ALL

        SELECT t.rid,
               t.d1,
               t.d2,
               t.event_date,
               t.topup_units,
               t.guarantee_units
        FROM transaction_by_date t
    ),

    adjustment_events AS (
        SELECT e.rid,
               e.d1,
               e.d2,
               e.event_date,
               SUM(e.topup_units) AS topup_units,
               SUM(e.guarantee_units) AS guarantee_units
        FROM adjustment_events_raw e
        GROUP BY e.rid,
                 e.d1,
                 e.d2,
                 e.event_date
    ),

    adjustment_cumulative AS (
        SELECT e.rid,
               e.d2,
               e.event_date,
               SUM(e.topup_units) OVER (
                   PARTITION BY e.rid
                   ORDER BY e.event_date
                   ROWS BETWEEN UNBOUNDED PRECEDING
                        AND CURRENT ROW
               ) AS topup_accum_units,
               SUM(e.guarantee_units) OVER (
                   PARTITION BY e.rid
                   ORDER BY e.event_date
                   ROWS BETWEEN UNBOUNDED PRECEDING
                        AND CURRENT ROW
               ) AS guarantee_accum_units
        FROM adjustment_events e
    ),

    adjustment_segments0 AS (
        SELECT e.rid,
               e.d2,
               e.event_date AS start_date,
               e.topup_accum_units,
               e.guarantee_accum_units,
               LEAD(e.event_date) OVER (
                   PARTITION BY e.rid
                   ORDER BY e.event_date
               ) AS next_date
        FROM adjustment_cumulative e
    ),

    adjustment_segments AS (
        SELECT rid,
               start_date,
               LEAST(
                   NVL(next_date, d2),
                   d2
               ) AS end_date,
               topup_accum_units,
               guarantee_accum_units
        FROM adjustment_segments0
        WHERE start_date < d2
    ),

    adjustment_totals AS (
        SELECT s.rid,
               SUM(
                   (
                       NVL(pe.cum_price, 0)
                       - NVL(ps.cum_price, 0)
                   ) * s.topup_accum_units
               ) AS topup_pav_sum,
               SUM(
                   (
                       NVL(pe.cum_price, 0)
                       - NVL(ps.cum_price, 0)
                   ) * s.guarantee_accum_units
               ) AS guarantee_pav_sum,
               SUM(s.end_date - s.start_date) AS total_days,
               SUM(
                   NVL(pe.cum_days, 0)
                   - NVL(ps.cum_days, 0)
               ) AS priced_days
        FROM adjustment_segments s
        LEFT JOIN price_prefix pe
          ON pe.price_date = s.end_date - 1
        LEFT JOIN price_prefix ps
          ON ps.price_date = s.start_date - 1
        GROUP BY s.rid
    )

    SELECT c.policy_code,
           c.policy_id,
           c.d2 - 1 AS lb_due_date,

           pt.pav_sum
           / NULLIF(pt.total_days, 0) AS pav_avg,

           NVL(
               at.topup_pav_sum
               / NULLIF(at.total_days, 0),
               0
           ) AS adj_topup,

           NVL(
               at.guarantee_pav_sum
               / NULLIF(at.total_days, 0),
               0
           ) AS adj_guarantee,

           CASE
                WHEN NVL(rf.has_reinstatement, 0) = 1
                  OR NVL(rf.has_partial_withdrawal, 0) = 1
                THEN 0
                ELSE (
                    (
                        pt.pav_sum
                        / NULLIF(pt.total_days, 0)
                    )
                    - NVL(
                        at.topup_pav_sum
                        / NULLIF(at.total_days, 0),
                        0
                    )
                    - NVL(
                        at.guarantee_pav_sum
                        / NULLIF(at.total_days, 0),
                        0
                    )
                ) * p.lb_rate
            END AS lb_amount,

            CASE
                WHEN NVL(rf.has_reinstatement, 0) = 1
                 AND NVL(rf.has_partial_withdrawal, 0) = 1
                THEN ''Reinstatement+ILP Partial Withdraw''
                WHEN NVL(rf.has_reinstatement, 0) = 1
                THEN ''Reinstatement''
                WHEN NVL(rf.has_partial_withdrawal, 0) = 1
                THEN ''ILP Partial Withdraw''
                ELSE NULL
            END AS reason_code

    FROM pav_totals pt
    JOIN contracts c
      ON c.rid = pt.rid
    JOIN adjustment_totals at
      ON at.rid = pt.rid
    LEFT JOIN reason_flags rf
      ON rf.rid = pt.rid
    CROSS JOIN params p
    WHERE pt.total_days > 0
      AND pt.priced_days = pt.total_days
      AND at.total_days > 0
      AND at.priced_days = at.total_days
) s
ON (
       t.policy_id = s.policy_id
)
WHEN MATCHED THEN UPDATE SET
    t.lb_due_date     = s.lb_due_date,
    t.pav_avg         = s.pav_avg,
    t.adj_topup       = s.adj_topup,
    t.adj_guarantee   = s.adj_guarantee,
    t.lb_amount       = s.lb_amount,
    t.reason_code     = s.reason_code,
    t.insert_time     = SYSDATE';

    EXECUTE IMMEDIATE l_sql
        USING
            p_anniversary_year,
            p_observation_start_date,
            p_observation_end_date,
            p_lb_rate;

    l_rows := SQL%ROWCOUNT;

    COMMIT;

    DBMS_OUTPUT.PUT_LINE(
        'Updated rows: ' || l_rows
    );
END;



