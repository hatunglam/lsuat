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
