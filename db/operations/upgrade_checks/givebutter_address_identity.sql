-- applied: the reviewed 1.3.0 body. pending: the released 1.2.0 body. Anything else is divergent.
SELECT CASE (SELECT md5(prosrc) FROM pg_proc WHERE oid = to_regprocedure('public.add_donation_payload_to_contributor(uuid,uuid,text)'))
  WHEN 'c1f9bed932e564ba6b318ef7d7cb6746' THEN 'applied'
  WHEN 'ef2640761b8b2c44be12b484c4feb600' THEN 'pending'
  ELSE 'unknown' END;
