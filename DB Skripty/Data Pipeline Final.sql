--------------------------------------------------------------------------------
-- DIPLOMOVÁ PRÁCA – SQL DATA PIPELINE PRE REKONŠTRUKCIU JÁZD, OBSADENOSTI
-- A PRÍPRAVU ML DATASETU
--
-- Účel skriptu:
-- 1. pripraviť a vyčistiť vstupné JDF / ticket dáta,
-- 2. zrekonštruovať realizované jazdy a ich sekvencie zastávok,
-- 3. namapovať lístky na konkrétne jazdy a zastávkové sekvencie,
-- 4. vypočítať obsadenosť na úrovni segmentov a jázd,
-- 5. pripraviť finálny tréningový dataset pre modelovanie.
--
-- Poznámky k použitiu:
-- - skript je písaný pre Oracle SQL,
-- - po vytvorení vstupných tabuliek je potrebné nahrať zdrojové dáta
--   do INPUT_LISTKY, INPUT_ZASSPOJE, INPUT_LINKY a INPUT_ZASTAVKY,
-- - následne sa pokračuje spracovaním od „KROK 1“.
--------------------------------------------------------------------------------

alter session set NLS_DATE_FORMAT = 'DD.MM.RR HH24:MI:SS';
commit;

/*
Pomocný PowerShell snippet na odstránenie koncových bodkočiarok v TXT exporte:

(Get-Content "202XListky.txt") |
ForEach-Object { $_ -replace ';$','' } |
Set-Content "202XListky.txt"
*/

--------------------------------------------------------------------------------
-- BLOK 0: Bezpečné vyčistenie prostredia pred novým spustením pipeline
--
-- Poznámka:
-- Tento blok maže len objekty vytvárané týmto pipeline skriptom.
-- Chyby „object does not exist“ sú ignorované, aby bol skript rerunnable.
--------------------------------------------------------------------------------
begin
    for rec in (
        select 'drop table dataset_jazdy_trening_v2 purge' as ddl from dual
        union all
        select 'drop table dataset_jazdy_trening_zaklad_v1 purge' as ddl from dual
        union all
        select 'drop view V_MAPA_QGIS_ZASTAVKY_AKTIVITA' as ddl from dual
        union all
        select 'drop view V_MAPA_QGIS_ZASTAVKY_PRITOMNOST_REALIZOVANYCH_JAZD' as ddl from dual
        union all
        select 'drop view V_MAPA_QGIS_ZASTAVKY_NASTUPY' as ddl from dual
        union all
        select 'drop view kontrola_LISTKY_MAP_DOVODY' as ddl from dual
        union all
        select 'drop table DATA_JAZDY_INSTANCIE_ZAKLAD purge' as ddl from dual
        union all
        select 'drop view V_JAZDY_OBS_CIELE' as ddl from dual
        union all
        select 'drop table DATA_JAZDY_SEGMENTY_OBSADENOSTI purge' as ddl from dual
        union all
        select 'drop table data_jazdy_zastavky_udalosti purge' as ddl from dual
        union all
        select 'drop table POM_LISTKY_INSTANCIE_JAZD purge' as ddl from dual
        union all
        select 'drop table POM_JAZDY_PARAMETRE purge' as ddl from dual
        union all
        select 'drop table pom_listky_zast_map purge' as ddl from dual
        union all
        select 'drop table POM_LISTKY_JAZDY_VERZIE purge' as ddl from dual
        union all
        select 'drop table POM_STROJ_VERZIE_VYBER purge' as ddl from dual
        union all
        select 'drop table POM_STROJ_VERZIE_SKORE purge' as ddl from dual
        union all
        select 'drop table POM_LISTKY_VERZIE_POCET purge' as ddl from dual
        union all
        select 'drop view V_LISTKY_VERZIE_KANDIDATI' as ddl from dual
        union all
        select 'drop table POM_JAZDY_JEDN_ZAST purge' as ddl from dual
        union all
        select 'drop table POM_JAZDY_DEF purge' as ddl from dual
        union all
        select 'drop table POM_JAZDY_SEGMENTY_DEF purge' as ddl from dual
        union all
        select 'drop table POM_JAZDY_ZAST_SKUT purge' as ddl from dual
        union all
        select 'drop view V_JAZDY_ZAST_KANDIDATI' as ddl from dual
        union all
        select 'drop view V_ZSP_CISTE' as ddl from dual
        union all
        select 'drop table POM_LISTKY_PLATNE purge' as ddl from dual
        union all
        select 'drop view V_LISTKY_CISTE' as ddl from dual
        union all
        select 'drop view V_LINKY_CISTE' as ddl from dual
        union all
        select 'drop sequence SEQ_ENT_ID' as ddl from dual
        union all
        select 'drop sequence SEQ_SPJ_ID' as ddl from dual
        union all
        select 'drop sequence SEQ_LNK_ID' as ddl from dual
        union all
        select 'drop table INPUT_LINKY purge' as ddl from dual
        union all
        select 'drop table INPUT_ZASSPOJE purge' as ddl from dual
        union all
        select 'drop table INPUT_LISTKY purge' as ddl from dual
    ) loop
        begin
            execute immediate rec.ddl;
        exception
            when others then
                if sqlcode not in (-942, -2289) then
                    raise;
                end if;
        end;
    end loop;
end;
/
purge recyclebin;
commit;

--------------------------------------------------------------------------------
-- BLOK 1: Vstupné tabuľky a sekvencie
--------------------------------------------------------------------------------

create table input_listky (
   driver_number              number not null,
   machine_number             number not null,
   bill_number                number not null,
   ticket_number              number not null,
   cancellation_ticket_number number,
   purchase_date              number not null,
   purchase_time              number not null,
   persons_count              number not null,
   route                      number not null,
   trip                       number not null,
   place_start                number not null,
   place_end                  number not null,
   tariff_distance            number not null,
   payment                    char(1) not null,
   entry_id                   number primary key
);

create sequence seq_ent_id
start with 1
increment by 1
cache 100000;

create table input_zasspoje (
   cislo_linky      number not null,
   cislo_spoje      number not null,
   cislo_tarifni    number not null,
   cislo_zastavky   number not null,
   kod_oznacniku    number null,
   cislo_stanoviste varchar2(48) null,
   pev_kod_1        varchar2(5) null,
   pev_kod_2        varchar2(5) null,
   pev_kod_3        varchar2(5) null,
   kilometry        number null,
   cas_prijezdu     varchar2(5) null,
   cas_odjezdu      varchar2(5) null,
   cas_prijezdu_min varchar2(5) null,
   cas_odjezdu_max  varchar2(5) null,
   rozliseni_linky  number not null,
   spoj_id          number primary key
);

create sequence seq_spj_id
start with 1
increment by 1
cache 100000;

create table input_linky (
   cislo_linky         number null,
   nazev_linky         varchar2(350) null,
   ic_dopravce         varchar2(10) null,
   typ_linky           char(1) null,
   dopravni_prostredek char(1) null,
   vylukovy_jr         number null,
   seskupeni_spoju     number null,
   pouziti_oznacniku   number null,
   jednosmerny_jr      number null,
   rezerva             varchar2(5) null,
   cislo_licence       varchar2(48) null,
   platnost_lic_od     varchar2(8) null,
   platnost_lic_do     varchar2(8) null,
   platnost_jr_od      varchar2(8) null,
   platnost_jr_do      varchar2(8) null,
   rozliseni_dopravce  number null,
   rozliseni_linky     number null,
   linka_id            number primary key
);

create sequence seq_lnk_id
start with 1
increment by 1
cache 100000;

create table input_zastavky (
   zastavka_cislo number,
   okres_zkrat    char(2),
   obec_nazov     varchar2(100),
   obec_c_nazov   varchar2(100),
   zastavka_nazov varchar2(100),
   zastavka_sirka float,
   zastavka_dlzka float
);
select * from input_listky;

--------------------------------------------------------------------------------
-- BLOK 2: Import zdrojových dát
--
-- V tejto chvíli treba do vyššie vytvorených INPUT_ tabuliek nahrať 
-- Listky (2020.csv, 2023.csv, 2024.csv, 2025.csv), 
-- Zasspoje (2020Zasspoje.csv, 2023Zasspoje.csv, 2024Zasspoje.csv, 2025Zasspoje.csv), 
-- Linky (2020Linky.csv, 2023Linky.csv, 2024Linky.csv, 2025Linky.csv) a 
-- Zastávky (STOPS.csv).
-- Na to používam sqlloader pomocou control súborov. Kazdy csv subor ma svoj korešpondujúci
-- ctl súbor.
-- sqlldr Meno/Heslo@dblink control=ctl
--------------------------------------------------------------------------------

/*
select count(*) from input_listky;
select count(*) from input_zasspoje;
select count(*) from input_linky;
select count(*) from input_zastavky;

select * from input_listky where route = 508411 order by purchase_date, purchase_time;
select * from input_zasspoje where cislo_zastavky = 50693 fetch first 100 rows only;
select * from input_linky fetch first 100 rows only;
select * from input_zastavky;
*/

-- BLOK 3: Prednastavenie dát a samotný pipeline
---------------------------------------------------------------------------------------------------------

-- KROK 1: Čistenie zdrojových dát
----------------------------------------------------
/*
    1. Pohlad na INPUT_LINKY podla datumov cez ktore su validne. Listok ma linku ale ta moze chodit viacere doby platnosti. 
    (Ake verzie liniek existuju, a ktore datumy su pre ne validne?)
*/
    create or replace view v_linky_ciste as
select
    lnk.linka_id,
    lnk.cislo_linky,
    trim(lnk.nazev_linky) as nazov_linky,
    lnk.ic_dopravce,
    lnk.typ_linky,
    lnk.dopravni_prostredek,
    lnk.vylukovy_jr,
    lnk.seskupeni_spoju,
    lnk.pouziti_oznacniku,
    lnk.jednosmerny_jr,
    lnk.cislo_licence,
    case
        when regexp_like(lnk.platnost_lic_od, '^\d{8}$')
        then to_date(lnk.platnost_lic_od, 'DDMMYYYY')
    end as platnost_lic_od_dt,
    case
        when regexp_like(lnk.platnost_lic_do, '^\d{8}$')
        then to_date(lnk.platnost_lic_do, 'DDMMYYYY')
    end as platnost_lic_do_dt,
    case
        when regexp_like(lnk.platnost_jr_od, '^\d{8}$')
        then to_date(lnk.platnost_jr_od, 'DDMMYYYY')
    end as platnost_jr_od_dt,
    case
        when regexp_like(lnk.platnost_jr_do, '^\d{8}$')
        then to_date(lnk.platnost_jr_do, 'DDMMYYYY')
    end as platnost_jr_do_dt,
    lnk.rozliseni_dopravce,
    lnk.rozliseni_linky
from input_linky lnk;

/*
    2. Pohlad na INPUT_LISTKY s premenou varchar2 atributov na type DATE
    a premenovanim atributov pre lepsiu prehladnost  
*/
create or replace view v_listky_ciste as
select
    listky.entry_id,
    listky.driver_number,
    listky.machine_number,
    listky.bill_number,
    listky.ticket_number,
    listky.cancellation_ticket_number,
    lpad(to_char(listky.purchase_date), 6, '0') as txt_datum_nakupu,
    lpad(to_char(listky.purchase_time), 6, '0') as txt_cas_nakupu,
    to_date(lpad(to_char(listky.purchase_date), 6, '0'), 'DDMMRR') as datum_prevadzky,
    to_date(
        lpad(to_char(listky.purchase_date), 6, '0') ||
        lpad(to_char(listky.purchase_time), 6, '0'),
        'DDMMRRHH24MISS'
    ) as cas_kupy,
    listky.persons_count,
    listky.route as cislo_linky,
    listky.trip as cislo_spoje,
    listky.place_start as nastup_zast_id,
    listky.place_end as vystup_zast_id,
    listky.tariff_distance,
    listky.payment,
    case
        when listky.cancellation_ticket_number is not null then 1
        else 0
    end as je_storno_riadok
from input_listky listky;

/*
    3. Odfiltrovanie "cancelled" listkov a duplikatov
*/
create table pom_listky_platne
nologging
as
select *
from (
    select
        c.*,
        row_number() over (
            partition by
                c.driver_number,
                c.machine_number,
                c.bill_number,
                c.ticket_number,
                c.cancellation_ticket_number,
                c.txt_datum_nakupu,
                c.txt_cas_nakupu,
                c.persons_count,
                c.cislo_linky,
                c.cislo_spoje,
                c.nastup_zast_id,
                c.vystup_zast_id,
                c.tariff_distance,
                c.payment
            order by c.entry_id
        ) as rn,
        count(*) over (
            partition by
                c.driver_number,
                c.machine_number,
                c.bill_number,
                c.ticket_number,
                c.cancellation_ticket_number,
                c.txt_datum_nakupu,
                c.txt_cas_nakupu,
                c.persons_count,
                c.cislo_linky,
                c.cislo_spoje,
                c.nastup_zast_id,
                c.vystup_zast_id,
                c.tariff_distance,
                c.payment
        ) as dup_pocet
    from v_listky_ciste c
)
where rn = 1
and je_storno_riadok = 0
  and not exists (
        select 'x'
        from v_listky_ciste storno
        where storno.machine_number = machine_number
          and storno.cancellation_ticket_number = ticket_number
);

drop table input_listky purge;

/*
    4. Pohlad pre vycistene Zasspoje podla popisu JDF.
    (stop info, nastavenie '<' a '|', uprava casu na minuty od polnoci pre lahsie porovnavanie)
*/

create or replace view v_zsp_ciste as
select
    zsp.spoj_id,
    zsp.cislo_linky,
    zsp.cislo_spoje,
    zsp.rozliseni_linky,
    zsp.cislo_tarifni,
    zsp.cislo_zastavky,
    zsp.kod_oznacniku,
    zsp.cislo_stanoviste,
    zsp.kilometry,

    trim(zsp.cas_prijezdu)     as cas_prijezdu_raw,
    trim(zsp.cas_odjezdu)      as cas_odjezdu_raw,
    trim(zsp.cas_prijezdu_min) as cas_prijezdu_min_raw,
    trim(zsp.cas_odjezdu_max)  as cas_odjezdu_max_raw,

    case
        when trim(zsp.cas_prijezdu) = '<'
          or trim(zsp.cas_odjezdu) = '<'
          or trim(zsp.cas_prijezdu_min) = '<'
          or trim(zsp.cas_odjezdu_max) = '<'
        then 1 else 0
    end as je_iny_smer,

    case
        when trim(zsp.cas_prijezdu) = '|'
          or trim(zsp.cas_odjezdu) = '|'
          or trim(zsp.cas_prijezdu_min) = '|'
          or trim(zsp.cas_odjezdu_max) = '|'
        then 1 else 0
    end as je_prejazd,

    case
        when regexp_like(trim(zsp.cas_prijezdu), '^\d{1,4}$')
        then floor(to_number(trim(zsp.cas_prijezdu)) / 100) * 60
           + mod(to_number(trim(zsp.cas_prijezdu)), 100)
    end as prijezd_minuty,

    case
        when regexp_like(trim(zsp.cas_odjezdu), '^\d{1,4}$')
        then floor(to_number(trim(zsp.cas_odjezdu)) / 100) * 60
           + mod(to_number(trim(zsp.cas_odjezdu)), 100)
    end as odjezd_minuty,

    case
        when regexp_like(trim(zsp.cas_prijezdu_min), '^\d{1,4}$')
        then floor(to_number(trim(zsp.cas_prijezdu_min)) / 100) * 60
           + mod(to_number(trim(zsp.cas_prijezdu_min)), 100)
    end as prijezd_min_minuty,

    case
        when regexp_like(trim(zsp.cas_odjezdu_max), '^\d{1,4}$')
        then floor(to_number(trim(zsp.cas_odjezdu_max)) / 100) * 60
           + mod(to_number(trim(zsp.cas_odjezdu_max)), 100)
    end as odjezd_max_minuty

from input_zasspoje zsp;


-- KROK 2: Rekonštrukcia štruktúry trás
----------------------------------------------------

/*
    5. Manazment seqvencii zastavok na trasach z ohladom na kilometre, resp. odvodenie postupnosti odvodenim kilometrov, casu alebo tarify.
    (Aka je postupnost zastavok na danej trase?)
*/

-- 5. a) Identifikacia zastavok ktore patria nejakej specifickej trase
create or replace view v_jazdy_zast_kandidati as
select
    zsp.*,
    coalesce(
        zsp.odjezd_minuty,
        zsp.prijezd_minuty,
        zsp.odjezd_max_minuty,
        zsp.prijezd_min_minuty
    ) as najlepsi_cas_min,

    case
        when zsp.je_iny_smer = 1 then 0
        when zsp.kilometry is not null then 1
        when zsp.je_prejazd = 1 then 1
        when coalesce(
            zsp.odjezd_minuty,
            zsp.prijezd_minuty,
            zsp.odjezd_max_minuty,
            zsp.prijezd_min_minuty
        ) is not null then 1
        else 0
    end as je_na_jazde
from v_zsp_ciste zsp;


-- 5. b) odvodenie sekvencie zastavok pre trasy podla kilometrov ak not null alebo odvodenim z atributov okolitych zastavok
-- alebo podla casu alebo podla tarify.

create table pom_jazdy_zast_skut
nologging
as
with zaklad as (
    select
        kand.*,

        count(case when kand.kilometry is not null then 1 end)
            over (
                partition by kand.cislo_linky, kand.cislo_spoje, kand.rozliseni_linky
            ) as km_pocet,

        count(case when kand.najlepsi_cas_min is not null then 1 end)
            over (
                partition by kand.cislo_linky, kand.cislo_spoje, kand.rozliseni_linky
            ) as cas_dlzka,

        last_value(case when kand.kilometry is not null then kand.kilometry end ignore nulls)
            over (
                partition by kand.cislo_linky, kand.cislo_spoje, kand.rozliseni_linky
                order by kand.cislo_tarifni
                rows between unbounded preceding and current row
            ) as pred_km,

        last_value(case when kand.kilometry is not null then kand.cislo_tarifni end ignore nulls)
            over (
                partition by kand.cislo_linky, kand.cislo_spoje, kand.rozliseni_linky
                order by kand.cislo_tarifni
                rows between unbounded preceding and current row
            ) as pred_tarif,

        first_value(case when kand.kilometry is not null then kand.kilometry end ignore nulls)
            over (
                partition by kand.cislo_linky, kand.cislo_spoje, kand.rozliseni_linky
                order by kand.cislo_tarifni
                rows between current row and unbounded following
            ) as dalsi_km,

        first_value(case when kand.kilometry is not null then kand.cislo_tarifni end ignore nulls)
            over (
                partition by kand.cislo_linky, kand.cislo_spoje, kand.rozliseni_linky
                order by kand.cislo_tarifni
                rows between current row and unbounded following
            ) as dalsi_tarif

    from v_jazdy_zast_kandidati kand
    where kand.je_na_jazde = 1
),
zoradene as (
    select
        zaklad.*,

        case
            when zaklad.km_pocet >= 2 then
                case
                    when zaklad.kilometry is not null then zaklad.kilometry

                    when zaklad.pred_km is not null
                     and zaklad.dalsi_km is not null
                     and zaklad.dalsi_tarif > zaklad.pred_tarif
                    then zaklad.pred_km
                         + ((zaklad.cislo_tarifni - zaklad.pred_tarif)
                         * (zaklad.dalsi_km - zaklad.pred_km)
                         / (zaklad.dalsi_tarif - zaklad.pred_tarif))

                    when zaklad.pred_km is not null
                     and zaklad.pred_tarif is not null
                    then zaklad.pred_km
                         + ((zaklad.cislo_tarifni - zaklad.pred_tarif) / 1000)

                    when zaklad.dalsi_km is not null
                     and zaklad.dalsi_tarif is not null
                    then zaklad.dalsi_km
                         - ((zaklad.dalsi_tarif - zaklad.cislo_tarifni) / 1000)
                end

            when zaklad.cas_dlzka >= 2 then
                zaklad.najlepsi_cas_min

            else
                zaklad.cislo_tarifni
        end as kluc_poradia,

        case
            when zaklad.km_pocet >= 2 and zaklad.kilometry is not null then 'KM_PRIAME'
            when zaklad.km_pocet >= 2 and zaklad.kilometry is null then 'KM_ODVODENE'
            when zaklad.cas_dlzka >= 2 then 'CAS_BACKUP'
            else 'TARIFA_BACKUP'
        end as metoda_poradia

    from zaklad
)
select
    zor.*,
    row_number() over (
        partition by zor.cislo_linky, zor.cislo_spoje, zor.rozliseni_linky
        order by zor.kluc_poradia, zor.cislo_tarifni, zor.spoj_id
    ) as seq_zast,

    count(*) over (
        partition by zor.cislo_linky, zor.cislo_spoje, zor.rozliseni_linky, zor.cislo_zastavky
    ) as id_zastavok_v_trase
from zoradene zor;


/*
    6. Transformacia sekvencii zastavok na segmenty:
    A -> B, B -> C, ...
*/
create table pom_jazdy_segmenty_def as
select
    zast.cislo_linky,
    zast.cislo_spoje,
    zast.rozliseni_linky,
    zast.seq_zast as poradie_zast_od,
    zast.cislo_zastavky as id_zast_od,
    zast.kilometry as km_od,
    zast.odjezd_minuty  as min_od,
    lead(zast.seq_zast) over (
        partition by zast.cislo_linky, zast.cislo_spoje, zast.rozliseni_linky
        order by zast.seq_zast
    ) as poradie_zast_do,
    lead(zast.cislo_zastavky) over (
        partition by zast.cislo_linky, zast.cislo_spoje, zast.rozliseni_linky
        order by zast.seq_zast
    ) as id_zast_do,
    lead(zast.kilometry) over (
        partition by zast.cislo_linky, zast.cislo_spoje, zast.rozliseni_linky
        order by zast.seq_zast
    ) as km_do,
    lead(zast.prijezd_minuty) over (
        partition by zast.cislo_linky, zast.cislo_spoje, zast.rozliseni_linky
        order by zast.seq_zast
    ) as min_do
from pom_jazdy_zast_skut zast;

-- 7. prehladna definicia samotnych tras. Listky bude treba mapovat na samotne jazdy, resp. verzie tras.
-- (Ake unikatne definovane trasy existuju a ake su ich validne datumy a atributy) 

create table pom_jazdy_def as
select distinct
    zast.cislo_linky,
    zast.cislo_spoje,
    zast.rozliseni_linky,
    lnk.nazov_linky,
    lnk.typ_linky,
    lnk.dopravni_prostredek,
    lnk.platnost_jr_od_dt,
    lnk.platnost_jr_do_dt
from pom_jazdy_zast_skut zast
join v_linky_ciste lnk
  on lnk.cislo_linky = zast.cislo_linky
 and lnk.rozliseni_linky = zast.rozliseni_linky;
 
-- KROK 3: Mapovanie lístkov na zrekonštruované trasy
----------------------------------------------------

-- 8. Vyfiltrovanie zastavok ktore sa nachadzaju v trase viac raz, niektore trasy mozu mat zastavku viac krat, napr okruzne jazdy. 

create table pom_jazdy_jedn_zast
nologging
as
select
    cislo_linky,
    cislo_spoje,
    rozliseni_linky,
    cislo_zastavky,
    seq_zast,
    kilometry
from pom_jazdy_zast_skut
where id_zastavok_v_trase = 1;

/*
   9. Mapovanie listkov na specificke verzie kandidatov tras a ich segmenty.
   Treba sa uistit ze jazdy cez segmenty sedia na specificke kostry tras.
   (Pouziva cislo_linky, cislo_spoja a datum_prevadzky. Tak isto pocita kolko na kolko verzii sadne{0,1,1+})
*/
-- a) mapovanie kandidatov cez listky s trasami zastavok (Listky x Trasy)
create or replace view v_listky_verzie_kandidati
as
select
    listky.entry_id,
    listky.datum_prevadzky,
    listky.cas_kupy,
    listky.driver_number,
    listky.machine_number,
    listky.bill_number,
    listky.ticket_number,
    listky.persons_count,
    listky.cislo_linky,
    listky.cislo_spoje,
    listky.nastup_zast_id,
    listky.vystup_zast_id,
    listky.tariff_distance,
    listky.payment,

    jaz.rozliseni_linky,
    jaz.platnost_jr_od_dt,
    jaz.platnost_jr_do_dt,

    nast.seq_zast as seq_nastupy,
    nast.kilometry as km_nastupy,

    vyst.seq_zast as seq_vystupy,
    vyst.kilometry as km_vystupy

from pom_listky_platne listky
join pom_jazdy_def jaz
  on jaz.cislo_linky = listky.cislo_linky
 and jaz.cislo_spoje = listky.cislo_spoje
 and jaz.platnost_jr_od_dt <= listky.datum_prevadzky
 and jaz.platnost_jr_do_dt >= listky.datum_prevadzky

left join pom_jazdy_jedn_zast nast
  on nast.cislo_linky = listky.cislo_linky
 and nast.cislo_spoje = listky.cislo_spoje
 and nast.rozliseni_linky = jaz.rozliseni_linky
 and nast.cislo_zastavky = listky.nastup_zast_id

left join pom_jazdy_jedn_zast vyst
  on vyst.cislo_linky = listky.cislo_linky
 and vyst.cislo_spoje = listky.cislo_spoje
 and vyst.rozliseni_linky = jaz.rozliseni_linky
 and vyst.cislo_zastavky = listky.vystup_zast_id;


-- b) scitanie vsetkych verzii na ktore sa kazdy listok hodi
create table pom_listky_verzie_pocet
nologging
as
select
    entry_id,
    count(*) as pocet_zhod_verzii
from v_listky_verzie_kandidati
group by entry_id;

-- c) Ohodnotenie kazdej verzie podla machine_number, casu a progresie nastupovani
-- na odstranenie nejednoznacnosti.
create table pom_stroj_verzie_skore
nologging
as
with detail as (
    select
        kand.*,
        lag(kand.seq_nastupy) over (
            partition by
                kand.datum_prevadzky,
                kand.machine_number,
                kand.cislo_linky,
                kand.cislo_spoje,
                kand.rozliseni_linky
            order by
                kand.cas_kupy,
                kand.entry_id
        ) as pred_seq_nastupy
    from v_listky_verzie_kandidati kand
)
select
    datum_prevadzky,
    machine_number,
    cislo_linky,
    cislo_spoje,
    rozliseni_linky,
    max(platnost_jr_od_dt) as platnost_jr_od_dt,

    count(*) as pocet_listkov,

    sum(case
            when seq_nastupy is not null then 1
            else 0
        end) as pocet_start_ok,

    sum(case
            when seq_vystupy is not null then 1
            else 0
        end) as pocet_koniec_ok,

    sum(case
            when seq_nastupy is not null
             and seq_vystupy is not null
             and seq_nastupy < seq_vystupy
            then 1
            else 0
        end) as pocet_trasa_ok,

    sum(case
            when pred_seq_nastupy is not null
             and seq_nastupy is not null
             and seq_nastupy < pred_seq_nastupy
            then 1
            else 0
        end) as pocet_poruseni_casu

from detail
group by
    datum_prevadzky,
    machine_number,
    cislo_linky,
    cislo_spoje,
    rozliseni_linky;


-- d) Vyber najlepsej verzie pre vsetky atributy
create table pom_stroj_verzie_vyber
nologging
as
with ranked as (
    select
        s.*,
        dense_rank() over (
            partition by
                s.datum_prevadzky,
                s.machine_number,
                s.cislo_linky,
                s.cislo_spoje
            order by
                s.pocet_poruseni_casu asc,
                case when s.pocet_start_ok = 0 then 1 else 0 end asc,
                s.pocet_trasa_ok desc,
                s.pocet_start_ok desc,
                s.pocet_koniec_ok desc,
                s.platnost_jr_od_dt desc,
                s.rozliseni_linky desc
        ) as poradie_verzie
    from pom_stroj_verzie_skore s
),
top_rows as (
    select
        r.*,
        count(case when r.poradie_verzie = 1 then 1 end) over (
            partition by
                r.datum_prevadzky,
                r.machine_number,
                r.cislo_linky,
                r.cislo_spoje
        ) as pocet_najlepsich_verzii
    from ranked r
)
select *
from top_rows
where poradie_verzie = 1;

-- f) Zmapovanie listkov ktore priliehaju unikatnej verzii, a pokus o urcenie jednoznacnosti pre tie ktore ich maju viac.
create table pom_listky_jazdy_verzie
nologging
as
with jednoznacne_ticket as (
    select
        kand.entry_id,
        kand.datum_prevadzky,
        kand.cas_kupy,
        kand.driver_number,
        kand.machine_number,
        kand.bill_number,
        kand.ticket_number,
        kand.persons_count,
        kand.cislo_linky,
        kand.cislo_spoje,
        kand.rozliseni_linky,
        kand.nastup_zast_id,
        kand.vystup_zast_id,
        kand.tariff_distance,
        kand.payment,
        p.pocet_zhod_verzii,
        kand.seq_nastupy,
        kand.km_nastupy,
        kand.seq_vystupy,
        kand.km_vystupy,
        'UNIKATNA_VERZIA' as status_verzie
    from v_listky_verzie_kandidati kand
    join pom_listky_verzie_pocet p
      on p.entry_id = kand.entry_id
    where p.pocet_zhod_verzii = 1
),
rozhodnute_strojom as (
    select
        kand.entry_id,
        kand.datum_prevadzky,
        kand.cas_kupy,
        kand.driver_number,
        kand.machine_number,
        kand.bill_number,
        kand.ticket_number,
        kand.persons_count,
        kand.cislo_linky,
        kand.cislo_spoje,
        kand.rozliseni_linky,
        kand.nastup_zast_id,
        kand.vystup_zast_id,
        kand.tariff_distance,
        kand.payment,
        p.pocet_zhod_verzii,
        kand.seq_nastupy,
        kand.km_nastupy,
        kand.seq_vystupy,
        kand.km_vystupy,
        'VERZIA_MACHINE_NUMBER' as status_verzie
    from v_listky_verzie_kandidati kand
    join pom_listky_verzie_pocet p
      on p.entry_id = kand.entry_id
    join pom_stroj_verzie_vyber vyber
      on vyber.datum_prevadzky = kand.datum_prevadzky
     and vyber.machine_number = kand.machine_number
     and vyber.cislo_linky = kand.cislo_linky
     and vyber.cislo_spoje = kand.cislo_spoje
     and vyber.rozliseni_linky = kand.rozliseni_linky
    where p.pocet_zhod_verzii > 1
      and vyber.pocet_najlepsich_verzii = 1
),
stale_ambiguous as (
    select
        listky.entry_id,
        listky.datum_prevadzky,
        listky.cas_kupy,
        listky.driver_number,
        listky.machine_number,
        listky.bill_number,
        listky.ticket_number,
        listky.persons_count,
        listky.cislo_linky,
        listky.cislo_spoje,
        cast(null as number) as rozliseni_linky,
        listky.nastup_zast_id,
        listky.vystup_zast_id,
        listky.tariff_distance,
        listky.payment,
        p.pocet_zhod_verzii,
        cast(null as number) as seq_nastupy,
        cast(null as number) as km_nastupy,
        cast(null as number) as seq_vystupy,
        cast(null as number) as km_vystupy,
        'NEJEDNOZNACNE_MAPOVANIE' as status_verzie
    from pom_listky_platne listky
    join pom_listky_verzie_pocet p
      on p.entry_id = listky.entry_id
    where p.pocet_zhod_verzii > 1
      and not exists (
            select 1
            from pom_stroj_verzie_vyber vyber
            where vyber.datum_prevadzky = listky.datum_prevadzky
              and vyber.machine_number = listky.machine_number
              and vyber.cislo_linky = listky.cislo_linky
              and vyber.cislo_spoje = listky.cislo_spoje
              and vyber.pocet_najlepsich_verzii = 1
      )
)
select * from jednoznacne_ticket
union all
select * from rozhodnute_strojom
union all
select * from stale_ambiguous;

-- 10. Mapovanie listkov ku nastupovacim/vystupovacim poziciam v sekvenciach tras
-- pokus o najdenie seq_nastupy, seq_vystupy, nastup km, vystup km, prejdene km a status trasy.
-- Podla nich je zaradeny do {JEDNOZNACNE_MAPOVANIE, NEJEDNOZNACNE_MAPOVANIE, CHYBA_[START/KONIEC], ZLY_POSTUP_ZASTAVOK}
-- Jedna sa teda o rfektivne premostenie listkov a zrekonstruovanych tras
-- Kazdy listok sa premeni na "pasaziera ktory cestuje zo sekvencie X do sekvencie Y na instancii jazdy" 
create table pom_listky_zast_map
nologging
as
select
    ver.entry_id,
    ver.datum_prevadzky,
    ver.cas_kupy,
    ver.driver_number,
    ver.machine_number,
    ver.bill_number,
    ver.ticket_number,
    ver.persons_count,
    ver.cislo_linky,
    ver.cislo_spoje,
    ver.rozliseni_linky,
    ver.nastup_zast_id,
    ver.vystup_zast_id,
    ver.tariff_distance,
    ver.payment,
    ver.pocet_zhod_verzii,
    ver.status_verzie,
    ver.seq_nastupy,
    ver.km_nastupy,
    ver.seq_vystupy,
    ver.km_vystupy,

    case
        when ver.km_nastupy is not null and ver.km_vystupy is not null
        then ver.km_vystupy - ver.km_nastupy
    end as prejdene_km,

    case
        when ver.status_verzie = 'NEJEDNOZNACNE_MAPOVANIE' then 'NEJEDNOZNACNE_MAPOVANIE'
        when ver.seq_nastupy is null then 'CHYBA_START'
        when ver.seq_vystupy is null then 'CHYBA_KONIEC'
        when ver.seq_nastupy >= ver.seq_vystupy then 'ZLY_POSTUP_ZASTAVOK'
        else 'JEDNOZNACNE_MAPOVANIE'
    end as status_trasy,

    case
        when ver.seq_nastupy is not null
         and ver.seq_vystupy is not null
         and ver.km_nastupy is not null
         and ver.km_vystupy is not null
        then abs((ver.km_vystupy - ver.km_nastupy) - ver.tariff_distance)
    end as tariff_km_delta

from pom_listky_jazdy_verzie ver;

/*
-- indexy
create index idx_pom_listky_zast_map_01
    on pom_listky_zast_map (
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky
    );

create index idx_pom_listky_zast_map_02
    on pom_listky_zast_map (status_trasy);

create index idx_pom_listky_zast_map_03
    on pom_listky_zast_map (entry_id);
*/

-- INTERMISSION
-- Casove statistiky okolo tras
create table pom_jazdy_parametre
nologging
as
select
    cislo_linky,
    cislo_spoje,
    rozliseni_linky,
    min(min_od) as zaciatok_plan_min,
    max(min_do) as koniec_plan_min,
    max(min_do) - min(min_od) as plan_trvanie_min
from pom_jazdy_segmenty_def
group by
    cislo_linky,
    cislo_spoje,
    rozliseni_linky;

-- Priradenie instancii jazd
create table pom_listky_instancie_jazd
nologging
as
with validne as (
    select
        m.*,
        p.plan_trvanie_min,

        lag(m.seq_nastupy) over (
            partition by
                m.datum_prevadzky,
                m.cislo_linky,
                m.cislo_spoje,
                m.rozliseni_linky,
                m.machine_number
            order by m.cas_kupy, m.entry_id
        ) as pred_seq_nastupy,

        lag(m.cas_kupy) over (
            partition by
                m.datum_prevadzky,
                m.cislo_linky,
                m.cislo_spoje,
                m.rozliseni_linky,
                m.machine_number
            order by m.cas_kupy, m.entry_id
        ) as pred_cas_kupy

    from pom_listky_zast_map m
    left join pom_jazdy_parametre p
      on p.cislo_linky = m.cislo_linky
     and p.cislo_spoje = m.cislo_spoje
     and p.rozliseni_linky = m.rozliseni_linky
    where m.status_trasy = 'JEDNOZNACNE_MAPOVANIE'
),
hranice as (
    select
        v.*,

        round((v.cas_kupy - v.pred_cas_kupy) * 1440) as medzera_min,

        case
            when v.pred_seq_nastupy is null then 1

            when v.seq_nastupy < v.pred_seq_nastupy then 1

            when round((v.cas_kupy - v.pred_cas_kupy) * 1440)
                 > greatest(20, round(nvl(v.plan_trvanie_min, 60) * 0.5))
            then 1

            else 0
        end as nova_instancia_flag
    from validne v
)
select
    h.*,

    sum(h.nova_instancia_flag) over (
        partition by
            h.datum_prevadzky,
            h.cislo_linky,
            h.cislo_spoje,
            h.rozliseni_linky,
            h.machine_number
        order by h.cas_kupy, h.entry_id
        rows between unbounded preceding and current row
    ) as poradie_instancie_stroja

from hranice h;


----------------------------------------------------
-- 11. Data ohladom toho ako sa data spracovavali.
-- Kolko listkov bolo namapovanych JEDNOZNACNE_MAPOVANIE, kolko AMBIGUOUS, kolkym chybaju zastavky
-- Aka konzistentna je tariffa v porovnani s mapovanou a odvodenou vzdialenostou
/*
select
    status_trasy,
    count(*) as pocet
from pom_listky_zast_map
group by status_trasy
order by pocet desc;
*/
/*
DATASET 2025
Pocet zastavok zoskladanych z postupnosti casov listkov, kilometrov alebo tariffy
NEJEDNOZNACNE_MAPOVANIE     0
JEDNOZNACNE_MAPOVANIE	    4365814
Pocet zastavok ktore som nebolo mozne plno zoskladat
CHYBA_START	                346099
CHYBA_KONIEC	            279265
ZLY_POSTUP_ZASTAVOK	        3896

DATASET 2024
Pocet zastavok zoskladanych z postupnosti casov listkov, kilometrov alebo tariffy
NEJEDNOZNACNE_MAPOVANIE     0
JEDNOZNACNE_MAPOVANIE	    11008935
Pocet zastavok ktore som nebolo mozne plno zoskladat
CHYBA_START	                951491
CHYBA_KONIEC	            828639
ZLY_POSTUP_ZASTAVOK	        15795

DATASET 2023
Pocet zastavok zoskladanych z postupnosti casov listkov, kilometrov alebo tariffy
NEJEDNOZNACNE_MAPOVANIE     0
JEDNOZNACNE_MAPOVANIE       17327698
Pocet zastavok ktore som nebolo mozne plno zoskladat
CHYBA_START	                1822209
CHYBA_KONIEC	            1642173
ZLY_POSTUP_ZASTAVOK	        15081

DATASET 2020
Pocet zastavok zoskladanych z postupnosti casov listkov, kilometrov alebo tariffy
NEJEDNOZNACNE_MAPOVANIE     0
JEDNOZNACNE_MAPOVANIE       11135584
Pocet zastavok ktore som nebolo mozne plno zoskladat
CHYBA_START	                1065608
CHYBA_KONIEC	            994322
ZLY_POSTUP_ZASTAVOK	        7174
*/

----------------------------------------------------
-- TABULKY A KONECNE OBSADENOSTI


-- KROK 4: Premena zmapovaných lístkov na tok pasažierov a obsadenosť
----------------------------------------------------------------------------------------------------
/*
   12. Pridanie nastupovania a vystupovania a celkovej zmeny v pocte pre kazdu zastavku segmentou
   V podstate premena mapovanych listkov na nastupne/vystupne udalosti.
   Kazdy validny listok pridava +persons_count pri nastupe a -persons_count na vystupe agregovane
   datumom, linkou, jazdou, verziou a zastavkovou sekvenciou.
   Ziskavame teda nastupy, vystupy a zmeny obsadenosti.
*/
drop table POM_LISTKY_JAZDY_VERZIE purge;
create table data_jazdy_zastavky_udalosti
nologging
as
select
    datum_prevadzky,
    cislo_linky,
    cislo_spoje,
    rozliseni_linky,
    machine_number,
    poradie_instancie_stroja,
    seq_zast,
    sum(nastupenia) as nastupenia,
    sum(vystupenia) as vystupenia,
    sum(total_zmena) as total_zmena
from (
    select
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky,
        machine_number,
        poradie_instancie_stroja,
        seq_nastupy as seq_zast,
        persons_count as nastupenia,
        0 as vystupenia,
        persons_count as total_zmena
    from pom_listky_instancie_jazd

    union all

    select
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky,
        machine_number,
        poradie_instancie_stroja,
        seq_vystupy as seq_zast,
        0 as nastupenia,
        persons_count as vystupenia,
        -persons_count as total_zmena
    from pom_listky_instancie_jazd
)
group by
    datum_prevadzky,
    cislo_linky,
    cislo_spoje,
    rozliseni_linky,
    machine_number,
    poradie_instancie_stroja,
    seq_zast;

drop table pom_listky_instancie_jazd purge;

/*
-- index
create index idx_data_jazdy_zastavky_udalosti
    on data_jazdy_zastavky_udalosti(datum_prevadzky, cislo_linky, cislo_spoje, rozliseni_linky, seq_zast);
*/
/*
   13. Tabulka s cielovimy datami. Kombinuje segmenty jazdy, udalosti zastavok a beziace kumulativne sumy
   pre vypocet obsadenosti pre kazdy segment. 
   Pre kazdy segment uklada zaciatocnu a nasledujucu zastavku, nastupy a vystupy na zaciatocnej a
   obsadenost na segmente zaciatocna-nasledovna,
   dlzka segmentu a casove trvanie segmentu.
   Toto je tabulka z ktorej potom mozeme ziskat maximalnu a priemernu obsadenost liniek.
   (Aka zmena v cisle pasazierov bola na kazdom segmente kazdej linky kazdej instancie jazdy.)

*/
create table data_jazdy_segmenty_obsadenosti
nologging
as
with instancie_jazd as (
    select
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky,
        machine_number,
        poradie_instancie_stroja
    from data_jazdy_zastavky_udalosti
    group by
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky,
        machine_number,
        poradie_instancie_stroja
)
select
    inst.datum_prevadzky,
    inst.machine_number,
    inst.poradie_instancie_stroja,
    seg.cislo_linky,
    seg.cislo_spoje,
    seg.rozliseni_linky,
    seg.poradie_zast_od,
    seg.poradie_zast_do,
    seg.id_zast_od,
    seg.id_zast_do,
    nvl(udal.nastupenia, 0) as nastupy_na_zac,
    nvl(udal.vystupenia, 0) as vystupy_na_zac,
    sum(nvl(udal.total_zmena, 0)) over (
        partition by
            inst.datum_prevadzky,
            inst.machine_number,
            inst.poradie_instancie_stroja,
            seg.cislo_linky,
            seg.cislo_spoje,
            seg.rozliseni_linky
        order by seg.poradie_zast_od
        rows between unbounded preceding and current row
    ) as obsadenost_na_segmente,
    seg.km_od,
    seg.km_do,
    seg.km_do - seg.km_od as km_segmentu,
    seg.min_od,
    seg.min_do,
    seg.min_do - seg.min_od as trvanie_segmentu_min
from instancie_jazd inst
join pom_jazdy_segmenty_def seg
  on seg.cislo_linky = inst.cislo_linky
 and seg.cislo_spoje = inst.cislo_spoje
 and seg.rozliseni_linky = inst.rozliseni_linky
left join data_jazdy_zastavky_udalosti udal
  on udal.datum_prevadzky = inst.datum_prevadzky
 and udal.cislo_linky = seg.cislo_linky
 and udal.cislo_spoje = seg.cislo_spoje
 and udal.rozliseni_linky = seg.rozliseni_linky
 and udal.machine_number = inst.machine_number
 and udal.poradie_instancie_stroja = inst.poradie_instancie_stroja
 and udal.seq_zast = seg.poradie_zast_od
where seg.poradie_zast_do is not null;


-- index pre obsadenosti segmentov
/*
create index ix_data_jazdy_segmenty_obs_1
    on data_jazdy_segmenty_obs(datum_prevadzky, cislo_linky, cislo_spoje, rozliseni_linky, id_zast_od);
*/
-- 14. Odvodenie priemernej a maximalnej obsadenosti segmentov
create or replace view v_jazdy_obs_ciele as
select
    seg.datum_prevadzky,
    seg.cislo_linky,
    seg.cislo_spoje,
    seg.rozliseni_linky,
    max(seg.obsadenost_na_segmente) as max_obsadenost,
    avg(seg.obsadenost_na_segmente) as priem_obsadenost_jedn,
    sum(seg.obsadenost_na_segmente * seg.km_segmentu)
        / nullif(sum(seg.km_segmentu), 0) as priem_obsadenost_km_vaz,
    sum(seg.obsadenost_na_segmente * seg.trvanie_segmentu_min)
        / nullif(sum(seg.trvanie_segmentu_min), 0) as priem_obsadenost_cas_vaz,
    sum(seg.nastupy_na_zac) as spolu_nastupy
from data_jazdy_segmenty_obsadenosti seg
group by
    seg.datum_prevadzky,
    seg.cislo_linky,
    seg.cislo_spoje,
    seg.rozliseni_linky;



-- 15. Rychla validacia a pohlad na premenu dat
/*
select *
from (
    select
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky,
        max_obsadenost,
        priem_obsadenost_km_vaz
    from v_jazdy_obs_ciele
    order by max_obsadenost desc
)
where rownum <= 20;
-- Ziadne negativne hodnoty.
*/
/*
select
    min(obsadenost_na_segmente) as min_obsadenost,
    max(obsadenost_na_segmente) as max_obsadenost
from data_jazdy_segmenty_obsadenosti;
-- min 0 | max 134 2025
-- min 0 | max 110 2024
-- min 0 | max 111 2023
-- min 0 | max 89  2020
-- Kontrola globalne maximalne a minimalne obsadene segmenty
with extremy as (
    select
        min(seg.obsadenost_na_segmente) as min_obsadenost,
        max(seg.obsadenost_na_segmente) as max_obsadenost
    from data_jazdy_segmenty_obsadenosti seg
)
select
    case
        when seg.obsadenost_na_segmente = ext.max_obsadenost then 'MAX_SEGMENT'
        when seg.obsadenost_na_segmente = ext.min_obsadenost then 'MIN_SEGMENT'
    end as typ_extremu,
    seg.datum_prevadzky,
    seg.cislo_linky,
    seg.cislo_spoje,
    seg.rozliseni_linky,
    seg.poradie_zast_od,
    seg.poradie_zast_do,
    seg.id_zast_od,
    seg.id_zast_do,
    seg.nastupy_na_zac,
    seg.vystupy_na_zac,
    seg.obsadenost_na_segmente,
    seg.km_segmentu,
    seg.trvanie_segmentu_min
from data_jazdy_segmenty_obsadenosti seg
cross join extremy ext
where seg.obsadenost_na_segmente = ext.max_obsadenost
   or seg.obsadenost_na_segmente = ext.min_obsadenost
order by
    typ_extremu asc,
    seg.datum_prevadzky,
    seg.cislo_linky,
    seg.cislo_spoje,
    seg.rozliseni_linky,
    seg.poradie_zast_od;
*/

/*
select * from data_jazdy_segmenty_obsadenosti where cislo_linky = 505406 and cislo_spoje = 9 and rozliseni_linky = 3
and datum_prevadzky = '26.06.23 00:00:00';

select * from pom_listky_platne where datum_prevadzky = '26.06.23 00:00:00' and cislo_linky = 505406 and cislo_spoje = 9 order by cas_kupy;
select * from input_linky where cislo_linky = 511410;
select * from pom_listky_platne where persons_count > 10;
select
    o.poradie_zast_od,
    o.id_zast_od,
    o.nastupy_na_zac,
    o.vystupy_na_zac,
    o.obsadenost_na_segmente
from data_jazdy_segmenty_obsadenosti o
where o.datum_prevadzky = to_date('20.08.20', 'DD.MM.RR')
  and o.cislo_linky = 511410
  and o.cislo_spoje = 107
  and o.rozliseni_linky = 7
order by o.poradie_zast_od;
*/

-- KROK 5: Zoskupenie segmentov na úroveň jednotlivých jázd
-- a následné zoskladanie trenovacich datasetov
-----------------------------------------------------------------------------------------------

-- 16. Zoskladanie na jeden riadok pre na jednu instanciu trasy
/*
    Jedna cesta linky za jeden den pre jeden riadok. 
    fact_trip_segment_occupancy je jeden riadok na jeden segment jednej instancie trasy jedneho dna. Teda zo zastavky A na zastavku B.
    Toto su vsetky zastavky trasy jedneho dna.
    Mohlo by byt lepsie pre trenovanie modela.
*/
create table data_jazdy_instancie_zaklad
nologging
as
with seg as (
    select
        jaz.datum_prevadzky,
        jaz.cislo_linky,
        jaz.cislo_spoje,
        jaz.rozliseni_linky,

        min(jaz.poradie_zast_od) as prve_poradie_od,
        max(jaz.poradie_zast_do) as posledne_poradie_do,

        min(jaz.id_zast_od) keep (
            dense_rank first order by jaz.poradie_zast_od
        ) as prve_id_zast,

        min(jaz.id_zast_do) keep (
            dense_rank last order by jaz.poradie_zast_do
        ) as posledne_id_zast,

        min(jaz.min_od) keep (
            dense_rank first order by jaz.poradie_zast_od
        ) as zaciatok_jazdy_min,

        max(jaz.min_do) keep (
            dense_rank last order by jaz.poradie_zast_do
        ) as koniec_jazdy_min,

        count(*) as pocet_segmentov,
        sum(nvl(jaz.km_segmentu, 0)) as dlzka_jazdy_km,

        sum(nvl(jaz.trvanie_segmentu_min, 0)) as trvanie_jazdy_segmentovy_sucet_min,

        sum(nvl(jaz.nastupy_na_zac, 0)) as spolu_nastupy,

        max(jaz.obsadenost_na_segmente) as max_obsadenost,
        avg(jaz.obsadenost_na_segmente) as priem_obsadenost_jedn,

        sum(jaz.obsadenost_na_segmente * nvl(jaz.km_segmentu, 0))
            / nullif(sum(nvl(jaz.km_segmentu, 0)), 0) as priem_obsadenost_km_vaz,

        sum(jaz.obsadenost_na_segmente * nvl(jaz.trvanie_segmentu_min, 0))
            / nullif(sum(nvl(jaz.trvanie_segmentu_min, 0)), 0) as priem_obsadenost_cas_vaz
    from data_jazdy_segmenty_obsadenosti jaz
    group by
        jaz.datum_prevadzky,
        jaz.cislo_linky,
        jaz.cislo_spoje,
        jaz.rozliseni_linky
),
stat_listky as (
    select
        map.datum_prevadzky,
        map.cislo_linky,
        map.cislo_spoje,
        map.rozliseni_linky,

        count(*) as pocet_platnych_listkov,
        sum(map.persons_count) as pocet_platnych_osob,

        min(map.cas_kupy) as prvy_nakup_ts,
        max(map.cas_kupy) as posledny_nakup_ts,

        round((max(map.cas_kupy) - min(map.cas_kupy)) * 1440) as trvanie_predaja_min
    from pom_listky_zast_map map
    where map.status_trasy = 'JEDNOZNACNE_MAPOVANIE'
    group by
        map.datum_prevadzky,
        map.cislo_linky,
        map.cislo_spoje,
        map.rozliseni_linky
)
select
    seg.datum_prevadzky,
    seg.cislo_linky,
    seg.cislo_spoje,
    seg.rozliseni_linky,

    lnk.nazov_linky,
    lnk.typ_linky,
    lnk.dopravni_prostredek,

    seg.prve_poradie_od,
    seg.posledne_poradie_do,
    seg.prve_id_zast,
    seg.posledne_id_zast,

    seg.zaciatok_jazdy_min,
    seg.koniec_jazdy_min,
    
    case
        when seg.zaciatok_jazdy_min is not null
        and seg.koniec_jazdy_min is not null
        then seg.koniec_jazdy_min - seg.zaciatok_jazdy_min

        when stat_listky.prvy_nakup_ts is not null
        and stat_listky.posledny_nakup_ts is not null
        then stat_listky.trvanie_predaja_min
    end as trvanie_jazdy_min,

    seg.pocet_segmentov,
    seg.dlzka_jazdy_km,

    nvl(stat_listky.pocet_platnych_listkov, 0) as pocet_platnych_listkov,
    nvl(stat_listky.pocet_platnych_osob, 0) as pocet_platnych_osob,
    seg.spolu_nastupy,

    seg.max_obsadenost,
    seg.priem_obsadenost_jedn,
    seg.priem_obsadenost_km_vaz,
    seg.priem_obsadenost_cas_vaz
from seg
left join v_linky_ciste lnk
  on lnk.cislo_linky = seg.cislo_linky
 and lnk.rozliseni_linky = seg.rozliseni_linky
left join stat_listky
  on stat_listky.datum_prevadzky = seg.datum_prevadzky
 and stat_listky.cislo_linky = seg.cislo_linky
 and stat_listky.cislo_spoje = seg.cislo_spoje
 and stat_listky.rozliseni_linky = seg.rozliseni_linky;

/*
create unique index idx_data_jazdy_instancie_zaklad_pk
    on data_jazdy_instancie_zaklad (
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky
    );
*/

-- quick check, či všetko vyzerá konzistentne. Nechceme záporné hodnoty.
/*
select
    count(*) as pocet_instancii_jazd,
    min(max_obsadenost) as min_max_obsadenost,
    max(max_obsadenost) as max_max_obsadenost,
    round(avg(max_obsadenost), 2) as priemer_max_obsadenosti
from data_jazdy_instancie_zaklad;

Očakávané orientačné hodnoty:
DATASET  pocet_jazd  min_max  max_max  avg_max
2023     1249754     1        111      11.06
2024     733981      1        110      13.00
2025     297144      1        134      12.75
2020     960160      0        98       10.19
*/

-- 3. Rozdelenie listkov ktore som vyhodil pocas krokov uprav podla finalneho dovodu.
/*
create or replace view kontrola_listky_map_dovody as
with dovody as (
    select
        'NO_VERSION_MATCH' as dovod,
        count(*) as pocet_riadkov,
        nvl(sum(listky.persons_count), 0) as pocet_osob
    from pom_listky_platne listky
    where not exists (
        select 1
        from pom_listky_jazdy_verzie ver
        where ver.entry_id = listky.entry_id
    )

    union all

    select
        map.status_trasy,
        count(*) as pocet_riadkov,
        nvl(sum(map.persons_count), 0) as pocet_osob
    from pom_listky_zast_map map
    group by map.status_trasy
)
select
    dovody.dovod,
    dovody.pocet_riadkov,
    dovody.pocet_osob,
    round(
        100 * dovody.pocet_riadkov / sum(dovody.pocet_riadkov) over (),
        2
    ) as pct_z_platnych_riadkov
from dovody
order by dovody.pocet_riadkov desc, dovody.dovod;
select * from kontrola_listky_map_dovody;
*/
/*
DATASET 2025
NEJEDNOZNACNE_MAPOVANIE	        0	        0	        0%      -> Nemozno presne poskladat cistu trasu od zaciatku do konca.
JEDNOZNACNE_MAPOVANIE	        4360566	    4433021	    87.3%   -> Listky ktore su uspesne pekne namapovane. Aka, ciste pekne sety.
CHYBA_START	                    346101	    352228	    6.93%   -> Linky zacinaju v inom kraji a koncia v sledovanom.
CHYBA_KONIEC	                279265	    283093	    5.59%   -> Linky zacinaju v sledovanom kraji a koncia v inom.
ZLY_POSTUP_ZASTAVOK	            9142	    9211	    0.18%   -> Linky zacinaju aj koncia v inom kraji ako sledovany.
NO_VERSION_MATCH	            0	        0	        0%      -> Listok sa nedalo namapovat na ziadnu linku.

DATASET 2024
NEJEDNOZNACNE_MAPOVANIE	        0	        0	        0%      -> Nemozno presne poskladat cistu trasu od zaciatku do konca.
JEDNOZNACNE_MAPOVANIE	        10544756	10696885	83.93%  -> Listky ktore su uspesne pekne namapovane. Aka, ciste pekne sety.
CHYBA_START	                    921952	    935427	    7.34%   -> Linky zacinaju v inom kraji a koncia v sledovanom.
CHYBA_KONIEC	                792456	    801058	    6.31%   -> Linky zacinaju v sledovanom kraji a koncia v inom.
NO_VERSION_MATCH	            289475	    294919	    2.3 %   -> Linky zacinaju aj koncia v inom kraji ako sledovany.
ZLY_POSTUP_ZASTAVOK	            15142	    15312	    0.12%   -> Listok sa nedalo namapovat na ziadnu linku.

DATASET 2023
NEJEDNOZNACNE_MAPOVANIE	        0	        0	        0%      -> Nemozno presne poskladat cistu trasu od zaciatku do konca.
JEDNOZNACNE_MAPOVANIE	        17596206	17718947	79.83%  -> Listky ktore su uspesne pekne namapovane. Aka, ciste pekne sety.
CHYBA_START	                    1818828	    1829685	    8.25%   -> Linky zacinaju v inom kraji a koncia v sledovanom.
CHYBA_KONIEC	                1639151	    1646005	    7.44%   -> Linky zacinaju v sledovanom kraji a koncia v inom.
NO_VERSION_MATCH	            971802	    978449	    4.41%   -> Linky zacinaju aj koncia v inom kraji ako sledovany.
ZLY_POSTUP_ZASTAVOK	            14940	    15019	    0.07%   -> Listok sa nedalo namapovat na ziadnu linku.

DATASET 2020
NEJEDNOZNACNE_MAPOVANIE	        0	        0	        0%      -> Nemozno presne poskladat cistu trasu od zaciatku do konca.
JEDNOZNACNE_MAPOVANIE	        11135584	11192448	84.34%  -> Listky ktore su uspesne pekne namapovane. Aka, ciste pekne sety.
CHYBA_START	                    1065608	    1071000	    8.07%   -> Linky zacinaju v inom kraji a koncia v sledovanom.
CHYBA_KONIEC	                994322	    997730	    7.53%   -> Linky zacinaju v sledovanom kraji a koncia v inom.
NO_VERSION_MATCH	            7174	    7176	    0.05%   -> Linky zacinaju aj koncia v inom kraji ako sledovany.
ZLY_POSTUP_ZASTAVOK	            917	        917	        0.01%   -> Listok sa nedalo namapovat na ziadnu linku.
*/



-- DOPLNKOVÉ POHĽADY PRE VIZUALIZÁCIU DÁT v QGIS
/*
1. Ciel: ziskat pocet zakupenych listkov pre kazdu zastavku
*/

create or replace view v_mapa_qgis_zastavky_nastupy as
select
    s.zastavka_cislo,
    s.okres_zkrat,
    s.obec_nazov,
    s.obec_c_nazov,
    s.zastavka_nazov,
    s.zastavka_dlzka as x,
    s.zastavka_sirka as y,
    count(m.entry_id) as pocet_listkov_nastup,
    nvl(sum(m.persons_count), 0) as pocet_osob_nastup
from input_zastavky s
left join pom_listky_zast_map m
  on m.nastup_zast_id = s.zastavka_cislo
 and m.status_trasy = 'JEDNOZNACNE_MAPOVANIE'
where s.zastavka_sirka <> 0
  and s.zastavka_dlzka <> 0
group by
    s.zastavka_cislo,
    s.okres_zkrat,
    s.obec_nazov,
    s.obec_c_nazov,
    s.zastavka_nazov,
    s.zastavka_dlzka,
    s.zastavka_sirka;

/*
2. Ciel: ziskat pocet vyskytov zastavok cez vsetky realizovane zmapovane jazdy a 
pocet realizovanych instancii jazd ktore maju kazdu zastavku aspon raz
*/

create or replace view v_mapa_qgis_zastavky_pritomnost_realizovanych_jazd as
with realizovane_instancie as (
    select distinct
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky
    from data_jazdy_zastavky_udalosti
),
vyskyty as (
    select
        z.cislo_zastavky,
        count(*) as pocet_vyskytov_v_realiz_jazdach
    from realizovane_instancie i
    join pom_jazdy_zast_skut z
      on z.cislo_linky = i.cislo_linky
     and z.cislo_spoje = i.cislo_spoje
     and z.rozliseni_linky = i.rozliseni_linky
    group by
        z.cislo_zastavky
),
instancie_so_zastavkou as (
    select
        x.cislo_zastavky,
        count(*) as pocet_realiz_instancii_so_zastavkou
    from (
        select distinct
            i.datum_prevadzky,
            i.cislo_linky,
            i.cislo_spoje,
            i.rozliseni_linky,
            z.cislo_zastavky
        from realizovane_instancie i
        join pom_jazdy_zast_skut z
          on z.cislo_linky = i.cislo_linky
         and z.cislo_spoje = i.cislo_spoje
         and z.rozliseni_linky = i.rozliseni_linky
    ) x
    group by
        x.cislo_zastavky
)
select
    s.zastavka_cislo,
    s.okres_zkrat,
    s.obec_nazov,
    s.obec_c_nazov,
    s.zastavka_nazov,
    s.zastavka_dlzka as x,
    s.zastavka_sirka as y,
    nvl(v.pocet_vyskytov_v_realiz_jazdach, 0) as pocet_vyskytov_v_realiz_jazdach,
    nvl(i.pocet_realiz_instancii_so_zastavkou, 0) as pocet_realiz_instancii_so_zastavkou
from input_zastavky s
left join vyskyty v
  on v.cislo_zastavky = s.zastavka_cislo
left join instancie_so_zastavkou i
  on i.cislo_zastavky = s.zastavka_cislo
where s.zastavka_sirka <> 0
  and s.zastavka_dlzka <> 0;


/*
3. Ciel: Ziskat sucet ludi ktory presli cez kazdu zastavku.
*/
create or replace view v_mapa_qgis_zastavky_aktivita as
with udalosti_stop as (
    select
        u.datum_prevadzky,
        u.cislo_linky,
        u.cislo_spoje,
        u.rozliseni_linky,
        z.cislo_zastavky,
        u.seq_zast,
        u.nastupenia,
        u.vystupenia,
        u.total_zmena
    from data_jazdy_zastavky_udalosti u
    join pom_jazdy_zast_skut z
      on z.cislo_linky = u.cislo_linky
     and z.cislo_spoje = u.cislo_spoje
     and z.rozliseni_linky = u.rozliseni_linky
     and z.seq_zast = u.seq_zast
),
seg_od as (
    select
        o.id_zast_od as cislo_zastavky,
        count(*) as pocet_odchodovych_segmentov,
        sum(o.obsadenost_na_segmente) as suma_obsadenosti_odchodovych_segmentov,
        avg(o.obsadenost_na_segmente) as priemer_obsadenosti_odchodovych_segmentov
    from data_jazdy_segmenty_obsadenosti o
    group by
        o.id_zast_od
),
udal_aggr as (
    select
        u.cislo_zastavky,
        sum(u.nastupenia) as suma_nastupeni,
        sum(u.vystupenia) as suma_vystupeni,
        sum(u.total_zmena) as suma_total_zmena
    from udalosti_stop u
    group by
        u.cislo_zastavky
)
select
    s.zastavka_cislo,
    s.okres_zkrat,
    s.obec_nazov,
    s.obec_c_nazov,
    s.zastavka_nazov,
    s.zastavka_dlzka as x,
    s.zastavka_sirka as y,
    nvl(seg.pocet_odchodovych_segmentov, 0) as pocet_odchodovych_segmentov,
    nvl(seg.suma_obsadenosti_odchodovych_segmentov, 0) as suma_obsadenosti_odchodovych_segmentov,
    nvl(seg.priemer_obsadenosti_odchodovych_segmentov, 0) as priemer_obsadenosti_odchodovych_segmentov,
    nvl(ud.suma_nastupeni, 0) as suma_nastupeni,
    nvl(ud.suma_vystupeni, 0) as suma_vystupeni,
    nvl(ud.suma_total_zmena, 0) as suma_total_zmena,
    nvl(seg.suma_obsadenosti_odchodovych_segmentov, 0)
      + nvl(ud.suma_vystupeni, 0) as aktivita_priepustnost
from input_zastavky s
left join seg_od seg
  on seg.cislo_zastavky = s.zastavka_cislo
left join udal_aggr ud
  on ud.cislo_zastavky = s.zastavka_cislo
where s.zastavka_sirka <> 0
  and s.zastavka_dlzka <> 0;

/*
    17. Uprava dat specificky na trenovanie modelov
*/

-- Základný trenovací dataset 
create table dataset_jazdy_trening_zaklad_v1
nologging
as
select
    z.datum_prevadzky,
    z.cislo_linky,
    z.cislo_spoje,
    z.rozliseni_linky,
    z.prve_id_zast as id_prvej_zast,
    z.posledne_id_zast as id_poslednej_zast,
    z.pocet_segmentov,
    z.dlzka_jazdy_km,
    z.zaciatok_jazdy_min,
    z.koniec_jazdy_min,

    case
        when z.koniec_jazdy_min >= z.zaciatok_jazdy_min
            then z.koniec_jazdy_min - z.zaciatok_jazdy_min
        else null
    end as trvanie_jazdy_min,

    floor(z.zaciatok_jazdy_min / 60) as casove_pasmo_60m,

    extract(year from z.datum_prevadzky) as rok,
    extract(month from z.datum_prevadzky) as mesiac,
    to_number(to_char(z.datum_prevadzky, 'IW')) as tyzden_roka_iso,
    trunc(z.datum_prevadzky) - trunc(z.datum_prevadzky, 'IW') + 1 as den_tyzdna_iso,

    case
        when trunc(z.datum_prevadzky) - trunc(z.datum_prevadzky, 'IW') + 1 in (6, 7)
            then 1
        else 0
    end as vikend_flag,

    z.max_obsadenost as ciel_max_obsadenost,
    z.priem_obsadenost_km_vaz as ciel_priem_obsadenost_km_vaz,
    z.spolu_nastupy as ciel_spolu_nastupy,
    z.pocet_platnych_osob as ciel_pocet_platnych_osob

from data_jazdy_instancie_zaklad z
where z.datum_prevadzky is not null
  and z.max_obsadenost is not null
  and z.priem_obsadenost_km_vaz is not null
  and z.pocet_segmentov is not null
  and z.pocet_segmentov > 0;


-- Trenovaci dataset rozšírený o historické prvky
create table dataset_jazdy_trening_v2
nologging
   as
      with b as (
         select d.*,
                avg(d.ciel_max_obsadenost)
                over(partition by d.cislo_linky,
                                  d.cislo_spoje,
                                  d.rozliseni_linky
                     order by d.datum_prevadzky
                   rows between 8 preceding and 1 preceding
                ) as hist_max_obs_8,
                avg(d.ciel_max_obsadenost)
                over(partition by d.cislo_linky,
                                  d.cislo_spoje,
                                  d.rozliseni_linky,
                                  d.den_tyzdna_iso
                     order by d.datum_prevadzky
                   rows between 4 preceding and 1 preceding
                ) as hist_max_obs_4_rovnaky_den,
                avg(d.ciel_priem_obsadenost_km_vaz)
                over(partition by d.cislo_linky,
                                  d.cislo_spoje,
                                  d.rozliseni_linky
                     order by d.datum_prevadzky
                   rows between 8 preceding and 1 preceding
                ) as hist_priem_km_vaz_8,
                avg(d.ciel_spolu_nastupy)
                over(partition by d.cislo_linky,
                                  d.cislo_spoje,
                                  d.rozliseni_linky
                     order by d.datum_prevadzky
                   rows between 8 preceding and 1 preceding
                ) as hist_spolu_nastupy_8,
                stddev(d.ciel_max_obsadenost)
                over(partition by d.cislo_linky,
                                  d.cislo_spoje,
                                  d.rozliseni_linky
                     order by d.datum_prevadzky
                   rows between 8 preceding and 1 preceding
                ) as hist_std_max_obs_8,
                count(*)
                over(partition by d.cislo_linky,
                                  d.cislo_spoje,
                                  d.rozliseni_linky
                     order by cast(d.datum_prevadzky as timestamp)
                   range between interval '56' day preceding and interval '1' second preceding
                ) as hist_pocet_jazd_56d
           from dataset_jazdy_trening_zaklad_v1 d
      )
      select *
        from b;

/*
-- Selekty pre kontrolu by the očko:

select count(*) from (
with preplnene as (
    select
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky,
        max_obsadenost
    from v_jazdy_obs_ciele
    where max_obsadenost > 60
)
select
    p.datum_prevadzky,
    p.cislo_linky,
    p.cislo_spoje,
    p.rozliseni_linky,
    p.max_obsadenost,
    count(distinct m.machine_number) as pocet_strojov,
    count(*) as pocet_listkov,
    sum(m.persons_count) as pocet_osob
from preplnene p
join pom_listky_zast_map m
  on m.datum_prevadzky = p.datum_prevadzky
 and m.cislo_linky = p.cislo_linky
 and m.cislo_spoje = p.cislo_spoje
 and m.rozliseni_linky = p.rozliseni_linky
where m.status_trasy = 'JEDNOZNACNE_MAPOVANIE'
group by
    p.datum_prevadzky,
    p.cislo_linky,
    p.cislo_spoje,
    p.rozliseni_linky,
    p.max_obsadenost
order by
    p.max_obsadenost desc,
    pocet_strojov desc
) where pocet_strojov > 1;

select count(*) from (
with q as (
    select
        j.*,
        lag(j.kilometry) over (
            partition by j.cislo_linky, j.cislo_spoje, j.rozliseni_linky
            order by j.seq_zast
        ) as pred_km_seq,
        lag(j.najlepsi_cas_min) over (
            partition by j.cislo_linky, j.cislo_spoje, j.rozliseni_linky
            order by j.seq_zast
        ) as pred_cas_seq
    from pom_jazdy_zast_skut j
)
select
    cislo_linky,
    cislo_spoje,
    rozliseni_linky,
    seq_zast,
    cislo_tarifni,
    cislo_zastavky,
    kilometry,
    pred_km_seq,
    najlepsi_cas_min,
    pred_cas_seq,
    metoda_poradia
from q
where (kilometry is not null and pred_km_seq is not null and kilometry < pred_km_seq)
   or (najlepsi_cas_min is not null and pred_cas_seq is not null and najlepsi_cas_min < pred_cas_seq)
order by
    cislo_linky,
    cislo_spoje,
    rozliseni_linky,
    seq_zast
);

with preplnene as (
    select
        datum_prevadzky,
        cislo_linky,
        cislo_spoje,
        rozliseni_linky,
        max_obsadenost
    from v_jazdy_obs_ciele
    where max_obsadenost > 60
)
select
    p.datum_prevadzky,
    p.cislo_linky,
    p.cislo_spoje,
    p.rozliseni_linky,
    p.max_obsadenost,
    count(*) as pocet_listkov,
    round(avg(m.tariff_km_delta), 2) as avg_tariff_km_delta,
    max(m.tariff_km_delta) as max_tariff_km_delta
from preplnene p
join pom_listky_zast_map m
  on m.datum_prevadzky = p.datum_prevadzky
 and m.cislo_linky = p.cislo_linky
 and m.cislo_spoje = p.cislo_spoje
 and m.rozliseni_linky = p.rozliseni_linky
where m.status_trasy = 'JEDNOZNACNE_MAPOVANIE'
group by
    p.datum_prevadzky,
    p.cislo_linky,
    p.cislo_spoje,
    p.rozliseni_linky,
    p.max_obsadenost
order by
    p.max_obsadenost desc;
*/
