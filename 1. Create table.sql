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
