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
    prc_calc_lb_cuvl235_adj_uat_v4(
        p_input_table             => 'ebao_ls.liam',
        p_output_table            => 'ebao_ls.liam',
        p_anniversary_year        => 5,
        p_lb_rate                 => 0.05,
        p_observation_start_date  => DATE '2026-01-01',
        p_observation_end_date    => DATE '2026-12-31'
    );
END;

commit;