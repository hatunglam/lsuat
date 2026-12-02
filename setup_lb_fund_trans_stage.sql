/*
  Create the permanent transaction staging table and indexes if they do not
  already exist, then load the transactions required by the LB calculation.

  This is a permanent table, not a Global Temporary Table.
  Do not run the INSERT section again for the same period unless duplicate
  rows are intentionally allowed.
*/

BEGIN
    EXECUTE IMMEDIATE '
        CREATE TABLE ebao_ls.lb_fund_trans_stage_liam (
            trans_id                NUMBER,
            policy_id               NUMBER,
            pricing_effective_date  DATE,
            deal_time               DATE,
            fund_code               VARCHAR2(20),
            distri_type             VARCHAR2(4),
            buy_sell                NUMBER,
            trans_units             NUMBER
        )';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -955 THEN
            RAISE;
        END IF;
END;
/

BEGIN
    EXECUTE IMMEDIATE '
        CREATE INDEX ebao_ls.lb_ft_stage_idx1
        ON ebao_ls.lb_fund_trans_stage_liam (
            policy_id,
            pricing_effective_date
        )';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -955 THEN
            RAISE;
        END IF;
END;
/

BEGIN
    EXECUTE IMMEDIATE '
        CREATE INDEX ebao_ls.lb_ft_stage_idx2
        ON ebao_ls.lb_fund_trans_stage_liam (
            deal_time
        )';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -955 THEN
            RAISE;
        END IF;
END;
/

BEGIN
    EXECUTE IMMEDIATE '
        CREATE INDEX ebao_ls.lb_ft_stage_idx3
        ON ebao_ls.lb_fund_trans_stage_liam (
            policy_id,
            deal_time
        )';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -955 THEN
            RAISE;
        END IF;
END;
/

/*
  Load transactions from the earliest issue date through 31-Oct-2026.
  The upper bound is exclusive and therefore is 01-Nov-2026.
*/

INSERT /*+ append */ INTO ebao_ls.lb_fund_trans_stage_liam (
    trans_id,
    policy_id,
    pricing_effective_date,
    deal_time,
    fund_code,
    distri_type,
    buy_sell,
    trans_units
)
SELECT /*+ leading(lb fta ft)
           use_nl(fta ft cdt)
           index(fta IDX_FUND_TRANS_APPLY__POLCY_ID)
           index(ft IDX_FUND_TRANS__APPLY_ID) */
       ft.trans_id,
       ft.policy_id,
       ft.pricing_effective_date,
       ft.deal_time,
       ft.fund_code,
       fta.distri_type,
       cdt.buy_sell,
       ft.trans_units
FROM (
    SELECT /*+ materialize */
           DISTINCT policy_id
    FROM ebao_ls.lb_cuvl235
    WHERE policy_id IS NOT NULL
      AND commencement_date IS NOT NULL
) lb
JOIN ebao_ls.t_fund_trans_apply fta
  ON fta.policy_id = lb.policy_id
JOIN ebao_ls.t_fund_trans ft
  ON ft.apply_id = fta.apply_id
JOIN ebao_ls.t_capital_distri_type cdt
  ON cdt.distri_type = fta.distri_type
WHERE ft.fund_code = 'UV02'
  AND ft.deal_time >= (
      SELECT MIN(TRUNC(commencement_date))
      FROM ebao_ls.lb_cuvl235
      WHERE policy_id IS NOT NULL
        AND commencement_date IS NOT NULL
  )
  AND ft.deal_time < DATE '2026-11-01'
  AND fta.distri_type IN ('3', '53', '85');

COMMIT;

SELECT COUNT(*) AS staged_transaction_rows
FROM ebao_ls.lb_fund_trans_stage_liam;

