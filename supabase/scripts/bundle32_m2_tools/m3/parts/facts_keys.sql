  -- 회원권 주문의 uuid·주문번호·mul_no 를 경보·통보 판정에 합친다(7-7). 회원권 주문·동의 행이 있으면 완전 삭제 대신 익명화(RESTRICT FK).
  SELECT v_order_id_texts || COALESCE(array_agg(o.id::text), '{}'),
         v_order_keys || COALESCE(array_agg(o.order_id), '{}'),
         v_mul_nos || COALESCE(array_agg(o.mul_no) FILTER (WHERE o.mul_no IS NOT NULL), '{}')
    INTO v_order_id_texts, v_order_keys, v_mul_nos
    FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id;
  v_has_orders := v_has_orders
    OR EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.user_id = p_user_id)
    OR EXISTS (SELECT 1 FROM public.market_pass_checkout_acks a WHERE a.user_id = p_user_id);
