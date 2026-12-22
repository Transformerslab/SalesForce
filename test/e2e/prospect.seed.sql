begin;
select t.as_user('p2b1');
select public.api_prospect_create('{"company":"บริษัท ใหม่จริง จำกัด","products":"IL","status":"New Business","probability":0.25}')->>'id';
reset role;
commit;
