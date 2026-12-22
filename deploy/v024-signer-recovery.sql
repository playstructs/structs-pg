-- Deploy structs-pg:v024-signer-recovery
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;

-- External signups have no role-key maintenance loop. Preserve both requests
-- and their proof snapshots. A cancelled identity can have only one successor.
CREATE TABLE signer.v024_proxy_replacement (
    original_id integer PRIMARY KEY REFERENCES signer.tx_submission(tx_id) ON DELETE RESTRICT,
    replacement_id integer NOT NULL UNIQUE REFERENCES signer.tx_proxy_proof(tx_id) ON DELETE RESTRICT,
    CHECK (replacement_id<>original_id)
);
REVOKE ALL ON signer.v024_proxy_replacement FROM PUBLIC,structs_webapp,structs_tsa;
GRANT SELECT ON signer.v024_proxy_replacement TO structs_tsa;
CREATE TRIGGER proxy_replacement_immutable BEFORE UPDATE OR DELETE ON signer.v024_proxy_replacement
FOR EACH ROW EXECUTE FUNCTION signer.registration_proof_immutable();

-- The abort function already locks the queue row and submission. Do this
-- within the same commit so a lost acknowledgement cannot strand a signup.
CREATE FUNCTION signer.v024_replace_unsent_proxy() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE t signer.tx%ROWTYPE; r record; next_id integer;
BEGIN
    SELECT * INTO t FROM signer.tx WHERE id=NEW.tx_id AND claim_token=NEW.claim_token
        AND account_id=NEW.account_id AND status='claimed' AND contract='v022-1'
        AND module='structs' AND command='guild-membership-join-proxy'
        AND chain_id=NEW.chain_id AND prepared_height<4796000;
    IF NOT FOUND OR EXISTS (SELECT FROM signer.role_proxy_attempt WHERE tx_id=t.id) THEN
        RETURN NULL;
    END IF;

    SELECT * INTO r FROM structs.api_readiness();
    IF r.protocol='v0.22.0' AND r.observed_protocol='v0.22.0' THEN RETURN NULL; END IF;
    IF r.transaction_ready IS NOT TRUE OR r.protocol IS DISTINCT FROM 'v0.24.0'
        OR r.chain_id IS DISTINCT FROM NEW.chain_id OR r.indexed_height::bigint<4796000 THEN
        RAISE EXCEPTION 'wait for a current signup context before cancellation' USING ERRCODE='55000';
    END IF;

    -- Do not resurrect a withdrawn, completed, edited or superseded signup.
    -- Lock consent through enqueue. Recheck the original player and nonce,
    -- actor, guild permission, entry station and target eligibility.
    PERFORM FROM structs.player_pending p
    WHERE p.primary_address=t.args->>0 AND p.guild_id=t.object_id AND p.created_at<=t.created_at
        AND lower(p.pubkey)=t.args->>1 AND lower(p.signature)=t.args->>2
        AND t.flags=jsonb_strip_nulls(jsonb_build_object(
            'player-name',nullif(p.username,''),'player-pfp',nullif(p.pfp,''),
            'player-pfp-client-render-attributes',p.pfp_client_render_attributes::text))
    FOR SHARE;
    IF NOT FOUND OR signer.proxy_context_check_v022(t.id,NEW.address) IS NOT TRUE THEN
        RETURN NULL;
    END IF;

    next_id:=(signer.create_proxy_transaction_v022(t.requested_player_id,t.object_id,
        t.args->>0,t.args->>1,t.args->>2,t.flags)->>'id')::integer;
    -- Separate queries can see a newer indexed block under READ COMMITTED.
    -- Never bind a user's proof to a different identity or nonce.
    IF NOT EXISTS (
        SELECT FROM signer.tx_proxy_proof old_proof JOIN signer.tx_proxy_proof fresh
          USING (guild_id,address,player_id,proof_nonce)
        WHERE old_proof.tx_id=t.id AND fresh.tx_id=next_id AND fresh.source_height>=4796000
    ) THEN
        RAISE EXCEPTION 'signup context changed during replacement' USING ERRCODE='55000';
    END IF;
    INSERT INTO signer.v024_proxy_replacement VALUES (t.id,next_id);
    RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION signer.v024_replace_unsent_proxy() FROM PUBLIC,structs_webapp,structs_tsa;
CREATE TRIGGER v024_replace_unsent_proxy AFTER UPDATE OF state ON signer.tx_submission
FOR EACH ROW WHEN (OLD.state='prepared' AND NEW.state='cancelled' AND OLD.source_height<4796000
    AND NEW.send_started_at IS NULL AND NEW.check_tx IS NULL AND NEW.deliver_tx IS NULL)
EXECUTE FUNCTION signer.v024_replace_unsent_proxy();
COMMIT;
