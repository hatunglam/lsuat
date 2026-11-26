--Create target table
CREATE TABLE liam (
    POLICY_CODE       VARCHAR2(500),
    POLICY_ID         NUMBER,
    COMMENCEMENT_DATE DATE,
    LB_DUE_DATE       DATE,
    PAV_AVG           NUMBER,
    ADJ_TOPUP         NUMBER,
    ADJ_GUARANTEE     NUMBER,
    LB_AMOUNT         NUMBER,
    INSERT_TIME       DATE,
    REASON_CODE         VARCHAR2(500)
);

create index liam_IDX1 on liam (policy_id);

INSERT INTO liam
  (policy_id)
  SELECT a.policy_id
    FROM ebao_ls.t_bonus_chg_his a
   WHERE a.bonus_type_name = 'LB Based on Average PAV'
     and a.price_effective_date >= '01 JAN 2026'
     and a.inserted_by = 401;
COMMIT;--3271

update liam a
   set a.policy_code =
       (select b.policy_code
          from ebao_ls.t_contract_master b
         where a.policy_id = b.policy_id)
 where exists (select *
          from ebao_ls.t_contract_master b
         where a.policy_id = b.policy_id);

update liam a
   set a.commencement_date =
       (select b.validate_date
          from ebao_ls.t_contract_master b
         where a.policy_id = b.policy_id)
 where exists (select *
          from ebao_ls.t_contract_master b
         where a.policy_id = b.policy_id);
commit;

--Run procedure to calculation LB
update ebao_ls.liam a
   set a.lb_due_date   = null,
       a.pav_avg       = null,
       a.adj_topup     = null,
       a.adj_guarantee = null,
       a.lb_amount     = null,
       a.insert_time   = null,
       a.reason_code   = null;
commit;

BEGIN
    prc_calc_lb_cuvl235_adj_uat_v2(
        p_input_table             => 'ebao_ls.liam',
        p_output_table            => 'ebao_ls.liam',
        p_anniversary_year        => 5,
        p_lb_rate                 => 0.05,
        p_observation_start_date  => DATE '2026-01-01',
        p_observation_end_date    => DATE '2026-12-31'
    );
END;

commit;



--Compare the results
--PAV_AVG
select a.policy_id, a.pav_avg as DVA, b.avg_pav as LS_UAT, b.reason
  from ebao_ls.liam a, ebao_ls.t_bonus_chg_his b
 where a.policy_id = b.policy_id
   and b.bonus_type_name = 'LB Based on Average PAV'
   and b.price_effective_date >= '01 JAN 2026'
   and b.inserted_by = 401
   and a.reason_code is null
   and abs(a.pav_avg - b.avg_pav) > 1;--79

--ADJ_TOPUP
select a.policy_id, a.adj_topup as DVA, b.adj_topup as LS_UAT, b.reason
  from ebao_ls.liam a, ebao_ls.t_bonus_chg_his b
 where a.policy_id = b.policy_id
   and b.bonus_type_name = 'LB Based on Average PAV'
   and b.price_effective_date >= '01 JAN 2026'
   and b.inserted_by = 401
   and a.reason_code is null
   and abs(a.adj_topup - b.adj_topup) > 1;--18
   
--ADJ_GUARANTEE
select a.policy_id, a.adj_guarantee as DVA, b.adj_guarantee as LS_UAT, b.reason
  from ebao_ls.liam a, ebao_ls.t_bonus_chg_his b
 where a.policy_id = b.policy_id
   and b.bonus_type_name = 'LB Based on Average PAV'
   and b.price_effective_date >= '01 JAN 2026'
   and b.inserted_by = 401
   and a.reason_code is null
   and abs(a.adj_guarantee - b.adj_guarantee) > 1;--3
   
--LB amount
select count(*)
  from ebao_ls.liam a, ebao_ls.t_bonus_chg_his b
 where a.policy_id = b.policy_id
   and b.bonus_type_name = 'LB Based on Average PAV'
   and b.price_effective_date >= '01 JAN 2026'
   and b.inserted_by = 401
   and a.reason_code is null
   and abs(a.lb_amount - b.transaction_amount) > 1;--2311
