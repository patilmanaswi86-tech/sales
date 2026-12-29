-- Run once in Supabase > SQL Editor
create table profiles(id uuid primary key references auth.users(id) on delete cascade,name text not null,role text not null default 'salesman' check(role in('admin','salesman')),active boolean not null default false);
create table retailers(id bigint generated always as identity primary key,shop text not null check(trim(shop)<>''),owner text not null check(trim(owner)<>''),mobile text not null unique check(mobile~'^[0-9]{10}$'),address text,gstin text,salesman_id uuid not null references profiles(id),credit_limit numeric(12,2) not null check(credit_limit>=0),opening numeric(12,2) not null default 0 check(opening>=0),active boolean not null default true);
create table products(id bigint generated always as identity primary key,name text not null unique check(trim(name)<>''),unit text not null,price numeric(12,2) not null check(price>=0),gst numeric(5,2) not null check(gst between 0 and 100),stock int not null check(stock>=0),min_stock int not null check(min_stock>=0),active boolean not null default true);
create table orders(id bigint generated always as identity primary key,client_id text not null,retailer_id bigint not null references retailers,salesman_id uuid not null references profiles,status text not null default 'Pending',total numeric(12,2) not null default 0,note text,created timestamptz not null default now(),unique(salesman_id,client_id));
create table items(id bigint generated always as identity primary key,order_id bigint not null references orders,product_id bigint not null references products,qty int not null check(qty>0),total numeric(12,2) not null);
create table payments(id bigint generated always as identity primary key,client_id text not null unique,retailer_id bigint not null references retailers,amount numeric(12,2) not null check(amount>0),mode text not null check(mode in('Cash','UPI','Bank transfer')),created timestamptz not null default now());

create function is_active() returns boolean language sql stable security definer set search_path=public as $$select exists(select 1 from profiles where id=auth.uid() and active)$$;
create function is_admin() returns boolean language sql stable security definer set search_path=public as $$select exists(select 1 from profiles where id=auth.uid() and active and role='admin')$$;
create function new_user() returns trigger language plpgsql security definer set search_path=public as $$begin insert into profiles(id,name) values(new.id,split_part(new.email,'@',1));return new;end$$;
create trigger on_user after insert on auth.users for each row execute function new_user();
insert into profiles(id,name) select id,split_part(email,'@',1) from auth.users on conflict do nothing;

alter table profiles enable row level security;alter table retailers enable row level security;alter table products enable row level security;
alter table orders enable row level security;alter table items enable row level security;alter table payments enable row level security;
create policy r on profiles for select using(id=auth.uid() or is_admin());
create policy u on profiles for update using(is_admin() and role='salesman') with check(is_admin() and role='salesman');
create policy r on retailers for select using(is_admin() or (is_active() and salesman_id=auth.uid()));
create policy w on retailers for all using(is_admin()) with check(is_admin());
create policy r on products for select using(is_active());
create policy w on products for all using(is_admin()) with check(is_admin());
create policy r on orders for select using(is_admin() or (is_active() and (salesman_id=auth.uid() or exists(select 1 from retailers x where x.id=retailer_id and x.salesman_id=auth.uid()))));
create policy r on items for select using(exists(select 1 from orders o where o.id=order_id));
create policy r on payments for select using(is_admin() or exists(select 1 from retailers x where x.id=retailer_id));
create policy w on payments for insert with check(is_admin());

revoke all on profiles,retailers,products,orders,items,payments from anon,authenticated;
grant select on profiles,retailers,products,orders,items,payments to authenticated;
grant insert,update on retailers,products to authenticated;
grant insert on payments to authenticated;
grant update(active) on profiles to authenticated;

create view balances with(security_invoker=true) as select r.*,
 r.opening+coalesce((select sum(total) from orders where retailer_id=r.id and status='Delivered'),0)-coalesce((select sum(amount) from payments where retailer_id=r.id),0) outstanding from retailers r;
create view report with(security_invoker=true) as select p.name,to_char(o.created at time zone 'Asia/Kolkata','YYYY-MM') as month,count(*) as orders,count(distinct o.retailer_id) as retailers,sum(o.total) as booked,
 coalesce(sum(o.total) filter(where o.status='Delivered'),0) as delivered,count(*) filter(where o.status='Cancelled') as cancelled
 from orders o join profiles p on p.id=o.salesman_id where is_admin() or o.salesman_id=auth.uid() group by p.id,p.name,2;
revoke all on balances,report from anon,authenticated;grant select on balances,report to authenticated;

create function place_order(p_client text,p_retailer bigint,p_items jsonb,p_note text) returns bigint language plpgsql security definer set search_path=public as $$
declare oid bigint;i record;p products;t numeric:=0;l numeric;
begin
 if not is_active() or is_admin() then raise exception 'Only active salesmen can place orders';end if;
 perform pg_advisory_xact_lock(hashtext(auth.uid()::text||p_client));
 select id into oid from orders where salesman_id=auth.uid() and client_id=p_client;
 if oid is not null then return oid;end if;
 if not exists(select 1 from retailers where id=p_retailer and salesman_id=auth.uid() and active) then raise exception 'Choose one of your retailers';end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add at least one product';end if;
 insert into orders(client_id,retailer_id,salesman_id,note) values(p_client,p_retailer,auth.uid(),left(p_note,200)) returning id into oid;
 for i in select * from jsonb_to_recordset(p_items) as x(product_id bigint,qty int) loop
  select * into p from products where id=i.product_id and active;
  if p.id is null or i.qty is null or i.qty<1 then raise exception 'Invalid product or quantity';end if;
  l:=round(p.price*i.qty*(100+p.gst)/100,2);t:=t+l;
  insert into items(order_id,product_id,qty,total) values(oid,p.id,i.qty,l);
 end loop;
 update orders set total=t where id=oid;return oid;
end$$;

create function set_status(p_id bigint,p_status text) returns void language plpgsql security definer set search_path=public as $$
declare o orders;r retailers;due numeric;i record;
begin
 if not is_admin() then raise exception 'Not allowed';end if;
 select * into o from orders where id=p_id for update;
 if o.id is null or not coalesce((o.status='Pending' and p_status in('Approved','Cancelled')) or (o.status='Approved' and p_status in('Processing','Cancelled')) or (o.status='Processing' and p_status in('Dispatched','Cancelled')) or (o.status='Dispatched' and p_status='Delivered'),false)
  then raise exception 'Order status has changed. Refresh the page.';end if;
 if p_status='Approved' then
  select * into r from retailers where id=o.retailer_id for update;
  due:=r.opening+coalesce((select sum(total) from orders where retailer_id=r.id and status in('Approved','Processing','Dispatched','Delivered')),0)-coalesce((select sum(amount) from payments where retailer_id=r.id),0);
  if due+o.total>r.credit_limit then raise exception 'Credit limit exceeded. Collect payment or raise the limit.';end if;
 end if;
 if p_status='Dispatched' then
  for i in select product_id,sum(qty) q from items where order_id=p_id group by product_id order by product_id loop
   update products set stock=stock-i.q where id=i.product_id and stock>=i.q;
   if not found then raise exception 'Not enough stock to dispatch';end if;
  end loop;
 end if;
 update orders set status=p_status where id=p_id;
end$$;
revoke execute on function place_order,set_status from public,anon;
grant execute on function place_order,set_status to authenticated;
