-- Activation evidence shared by the v024 signer tests.
INSERT INTO structs.struct_type(id,type,build_difficulty) VALUES (1,'Command Ship',160)
ON CONFLICT (id) DO UPDATE SET type=EXCLUDED.type,build_difficulty=EXCLUDED.build_difficulty;
INSERT INTO sync_state.v024_event VALUES
    ('structstestnet-111',4796000,repeat('A',64),'2026-10-30T00:00:00Z',0,-1,-1,0,
     'structs.structs.EventProductionDay','{}');
