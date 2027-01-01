p.item_category_mat IN ('fresh_tray', 'freezer_tray')
AND p.item_category_mat = ANY(string_to_array(replace('${String($env.SIGNATUREGATE_TRAY_RELEASE_FORMS || '').replace(/'/g, "''")}', ' ', ''), ','))
AND p.tray_state = p.item_category_mat
AND lower(btrim(COALESCE(p.package_class, ''))) <> 'sample'
AND (p.use_by IS NULL OR p.use_by >= CURRENT_DATE)
AND public.mp_inventory_location_eligible(p.storage_location_id)
AND EXISTS (SELECT 1 FROM public.strains ts WHERE ts.nocopk = p.strain_id AND ts.regulated)
AND NOT EXISTS (SELECT 1 FROM public._m2m_products_ecommerce_orders_ecommerce_orders x WHERE x.products_id = p.nocopk)
AND NOT EXISTS (SELECT 1 FROM public._m2m_ecommerce_orders_products_products x WHERE x.products_id = p.nocopk)
AND NOT EXISTS (SELECT 1 FROM public.mp_fulfillment_allocations x WHERE x.product_id = p.nocopk)
AND NOT EXISTS (SELECT 1 FROM public.mp_commerce_picks x WHERE x.product_id = p.nocopk)
