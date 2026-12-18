-- Schema for the RFM segmentation project (MySQL 8+)

CREATE TABLE customers (
    customer_id    INT PRIMARY KEY,
    customer_name  VARCHAR(100),
    home_outlet    VARCHAR(50),
    signup_date    DATE
);

CREATE TABLE orders (
    order_id       INT PRIMARY KEY,
    customer_id    INT NOT NULL,
    order_date     DATE NOT NULL,
    outlet         VARCHAR(50),
    channel        VARCHAR(20),
    bill_amount    DECIMAL(10, 2),
    FOREIGN KEY (customer_id) REFERENCES customers (customer_id)
);

CREATE INDEX idx_orders_customer_date ON orders (customer_id, order_date);

-- Load the CSVs (adjust the path for your machine):
-- LOAD DATA LOCAL INFILE 'data/customers.csv' INTO TABLE customers
--   FIELDS TERMINATED BY ',' IGNORE 1 LINES;
-- LOAD DATA LOCAL INFILE 'data/orders.csv' INTO TABLE orders
--   FIELDS TERMINATED BY ',' IGNORE 1 LINES;
