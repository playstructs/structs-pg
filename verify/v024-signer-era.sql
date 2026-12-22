-- Verify structs-pg:v024-signer-era on pg
BEGIN;
DO $$
DECLARE
    addr text := 'structs1'||repeat('q',38);
    proof_context jsonb := jsonb_build_object(
        'chain_id','structstestnet-111','protocol','v0.22.0','source_height','4795999',
        'player_id','1-42','address',addr,'proof_nonce','0','registered_player_id','','timeout_height','0'
    );
BEGIN
    IF signer.protocol_at('structstestnet-111',4795999) IS DISTINCT FROM 'v0.22.0'
       OR signer.protocol_at('structstestnet-111',4796000) IS DISTINCT FROM 'v0.24.0'
       OR signer.protocol_at('other',4796000) IS NOT NULL
       OR NOT signer.v024_proof_shape(repeat('a',64),'18446744073709551615')
       OR signer.v024_proof_shape(repeat('a',64),'18446744073709551616')
       OR signer.v024_proof_shape(repeat('a',64),'01') THEN RAISE EXCEPTION 'invalid protocol or input range'; END IF;

    PERFORM signer.registration_context('1-42',addr,'02'||repeat('ab',32),repeat('cd',64),16,proof_context);
    proof_context := proof_context || '{"source_height":"4796000"}'::jsonb;
    BEGIN
        PERFORM signer.registration_context('1-42',addr,'02'||repeat('ab',32),repeat('cd',64),16,proof_context);
        RAISE EXCEPTION 'registration accepted a stale protocol at activation';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;
    proof_context := proof_context || '{"protocol":"v0.24.0"}'::jsonb;
    PERFORM signer.registration_context('1-42',addr,'02'||repeat('ab',32),repeat('cd',64),16,proof_context);
END $$;
ROLLBACK;
