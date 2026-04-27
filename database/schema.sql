-- ============================================================
-- Banking Management System - Database Schema (MySQL 8.0+)
-- ============================================================
-- Part 1 of 4: Database layer
--   - Tables: users, accounts, transactions
--   - Stored procedures: deposit, withdraw, transfer
--   - All money-moving logic runs inside transactions for safety
-- ============================================================

DROP DATABASE IF EXISTS banking_system;
CREATE DATABASE banking_system
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_unicode_ci;
USE banking_system;


-- ============================================================
-- TABLES
-- ============================================================

-- ----------------------------------------
-- users
-- ----------------------------------------
-- One row per person who can log in. Role distinguishes
-- regular customers from admins (admins manage users/accounts).
CREATE TABLE users (
    user_id        BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    full_name      VARCHAR(120)    NOT NULL,
    email          VARCHAR(190)    NOT NULL,
    phone          VARCHAR(20)     NULL,
    password_hash  VARCHAR(255)    NOT NULL,
    role           ENUM('CUSTOMER','ADMIN') NOT NULL DEFAULT 'CUSTOMER',
    status         ENUM('ACTIVE','SUSPENDED','CLOSED') NOT NULL DEFAULT 'ACTIVE',
    created_at     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at     DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP
                                   ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (user_id),
    UNIQUE KEY uq_users_email (email),
    KEY idx_users_status (status)
) ENGINE=InnoDB;


-- ----------------------------------------
-- accounts
-- ----------------------------------------
-- One user can hold multiple accounts (e.g. checking + savings).
-- Balance is stored as DECIMAL to avoid floating-point money bugs.
CREATE TABLE accounts (
    account_id      BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    account_number  CHAR(16)        NOT NULL,
    user_id         BIGINT UNSIGNED NOT NULL,
    account_type    ENUM('CHECKING','SAVINGS') NOT NULL DEFAULT 'CHECKING',
    balance         DECIMAL(18,2)   NOT NULL DEFAULT 0.00,
    currency        CHAR(3)         NOT NULL DEFAULT 'USD',
    status          ENUM('ACTIVE','FROZEN','CLOSED') NOT NULL DEFAULT 'ACTIVE',
    created_at      DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at      DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP
                                    ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (account_id),
    UNIQUE KEY uq_accounts_number (account_number),
    KEY idx_accounts_user (user_id),
    CONSTRAINT fk_accounts_user
        FOREIGN KEY (user_id) REFERENCES users (user_id)
        ON UPDATE CASCADE ON DELETE RESTRICT,
    CONSTRAINT chk_accounts_balance_nonneg CHECK (balance >= 0)
) ENGINE=InnoDB;


-- ----------------------------------------
-- transactions
-- ----------------------------------------
-- Append-only ledger. Every deposit, withdrawal and transfer
-- writes one row here. Transfers write two rows (DEBIT + CREDIT)
-- linked by the same transfer_group_id.
CREATE TABLE transactions (
    transaction_id     BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
    account_id         BIGINT UNSIGNED NOT NULL,
    counterparty_id    BIGINT UNSIGNED NULL,    -- the other account in a transfer
    transfer_group_id  CHAR(36)        NULL,    -- UUID linking the two legs of a transfer
    tx_type            ENUM('DEPOSIT','WITHDRAWAL','TRANSFER_IN','TRANSFER_OUT') NOT NULL,
    amount             DECIMAL(18,2)   NOT NULL,
    balance_after      DECIMAL(18,2)   NOT NULL,
    description        VARCHAR(255)    NULL,
    status             ENUM('SUCCESS','FAILED','REVERSED') NOT NULL DEFAULT 'SUCCESS',
    created_at         DATETIME        NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (transaction_id),
    KEY idx_tx_account_time (account_id, created_at),
    KEY idx_tx_group (transfer_group_id),
    CONSTRAINT fk_tx_account
        FOREIGN KEY (account_id) REFERENCES accounts (account_id)
        ON UPDATE CASCADE ON DELETE RESTRICT,
    CONSTRAINT fk_tx_counterparty
        FOREIGN KEY (counterparty_id) REFERENCES accounts (account_id)
        ON UPDATE CASCADE ON DELETE RESTRICT,
    CONSTRAINT chk_tx_amount_positive CHECK (amount > 0)
) ENGINE=InnoDB;


-- ============================================================
-- STORED PROCEDURES
-- ============================================================
-- All money movement goes through these procedures so the
-- application layer cannot accidentally update a balance without
-- writing a matching ledger row.
-- ============================================================

DELIMITER $$

-- ----------------------------------------
-- sp_deposit(account_id, amount, description)
-- ----------------------------------------
DROP PROCEDURE IF EXISTS sp_deposit $$
CREATE PROCEDURE sp_deposit (
    IN  p_account_id   BIGINT UNSIGNED,
    IN  p_amount       DECIMAL(18,2),
    IN  p_description  VARCHAR(255),
    OUT p_transaction_id BIGINT UNSIGNED
)
BEGIN
    DECLARE v_status   VARCHAR(16);
    DECLARE v_new_bal  DECIMAL(18,2);

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_amount IS NULL OR p_amount <= 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Deposit amount must be positive';
    END IF;

    START TRANSACTION;

        SELECT status, balance + p_amount
          INTO v_status, v_new_bal
          FROM accounts
         WHERE account_id = p_account_id
         FOR UPDATE;

        IF v_status IS NULL THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Account not found';
        END IF;
        IF v_status <> 'ACTIVE' THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Account is not active';
        END IF;

        UPDATE accounts
           SET balance = v_new_bal
         WHERE account_id = p_account_id;

        INSERT INTO transactions
            (account_id, tx_type, amount, balance_after, description)
        VALUES
            (p_account_id, 'DEPOSIT', p_amount, v_new_bal, p_description);

        SET p_transaction_id = LAST_INSERT_ID();

    COMMIT;
END $$


-- ----------------------------------------
-- sp_withdraw(account_id, amount, description)
-- ----------------------------------------
DROP PROCEDURE IF EXISTS sp_withdraw $$
CREATE PROCEDURE sp_withdraw (
    IN  p_account_id   BIGINT UNSIGNED,
    IN  p_amount       DECIMAL(18,2),
    IN  p_description  VARCHAR(255),
    OUT p_transaction_id BIGINT UNSIGNED
)
BEGIN
    DECLARE v_status   VARCHAR(16);
    DECLARE v_balance  DECIMAL(18,2);
    DECLARE v_new_bal  DECIMAL(18,2);

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_amount IS NULL OR p_amount <= 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Withdrawal amount must be positive';
    END IF;

    START TRANSACTION;

        SELECT status, balance
          INTO v_status, v_balance
          FROM accounts
         WHERE account_id = p_account_id
         FOR UPDATE;

        IF v_status IS NULL THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Account not found';
        END IF;
        IF v_status <> 'ACTIVE' THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Account is not active';
        END IF;
        IF v_balance < p_amount THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Insufficient funds';
        END IF;

        SET v_new_bal = v_balance - p_amount;

        UPDATE accounts
           SET balance = v_new_bal
         WHERE account_id = p_account_id;

        INSERT INTO transactions
            (account_id, tx_type, amount, balance_after, description)
        VALUES
            (p_account_id, 'WITHDRAWAL', p_amount, v_new_bal, p_description);

        SET p_transaction_id = LAST_INSERT_ID();

    COMMIT;
END $$


-- ----------------------------------------
-- sp_transfer(from_account_id, to_account_id, amount, description)
-- ----------------------------------------
-- Atomic transfer between two accounts. Both legs commit together
-- or neither does. Rows are locked in deterministic id order to
-- avoid deadlocks when two transfers cross paths.
DROP PROCEDURE IF EXISTS sp_transfer $$
CREATE PROCEDURE sp_transfer (
    IN  p_from_account_id BIGINT UNSIGNED,
    IN  p_to_account_id   BIGINT UNSIGNED,
    IN  p_amount          DECIMAL(18,2),
    IN  p_description     VARCHAR(255),
    OUT p_transfer_group_id CHAR(36)
)
BEGIN
    DECLARE v_first_id   BIGINT UNSIGNED;
    DECLARE v_second_id  BIGINT UNSIGNED;
    DECLARE v_from_status VARCHAR(16);
    DECLARE v_to_status   VARCHAR(16);
    DECLARE v_from_balance DECIMAL(18,2);
    DECLARE v_to_balance   DECIMAL(18,2);
    DECLARE v_from_new     DECIMAL(18,2);
    DECLARE v_to_new       DECIMAL(18,2);
    DECLARE v_group_id    CHAR(36);

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_from_account_id = p_to_account_id THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Cannot transfer to the same account';
    END IF;
    IF p_amount IS NULL OR p_amount <= 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Transfer amount must be positive';
    END IF;

    -- Lock in ascending id order so two simultaneous transfers
    -- (A->B and B->A) cannot deadlock.
    IF p_from_account_id < p_to_account_id THEN
        SET v_first_id  = p_from_account_id;
        SET v_second_id = p_to_account_id;
    ELSE
        SET v_first_id  = p_to_account_id;
        SET v_second_id = p_from_account_id;
    END IF;

    SET v_group_id = UUID();

    START TRANSACTION;

        SELECT 1 FROM accounts WHERE account_id = v_first_id  FOR UPDATE;
        SELECT 1 FROM accounts WHERE account_id = v_second_id FOR UPDATE;

        SELECT status, balance INTO v_from_status, v_from_balance
          FROM accounts WHERE account_id = p_from_account_id;
        SELECT status, balance INTO v_to_status,   v_to_balance
          FROM accounts WHERE account_id = p_to_account_id;

        IF v_from_status IS NULL OR v_to_status IS NULL THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Account not found';
        END IF;
        IF v_from_status <> 'ACTIVE' OR v_to_status <> 'ACTIVE' THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Both accounts must be active';
        END IF;
        IF v_from_balance < p_amount THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Insufficient funds';
        END IF;

        SET v_from_new = v_from_balance - p_amount;
        SET v_to_new   = v_to_balance   + p_amount;

        UPDATE accounts SET balance = v_from_new WHERE account_id = p_from_account_id;
        UPDATE accounts SET balance = v_to_new   WHERE account_id = p_to_account_id;

        INSERT INTO transactions
            (account_id, counterparty_id, transfer_group_id,
             tx_type, amount, balance_after, description)
        VALUES
            (p_from_account_id, p_to_account_id, v_group_id,
             'TRANSFER_OUT', p_amount, v_from_new, p_description);

        INSERT INTO transactions
            (account_id, counterparty_id, transfer_group_id,
             tx_type, amount, balance_after, description)
        VALUES
            (p_to_account_id, p_from_account_id, v_group_id,
             'TRANSFER_IN', p_amount, v_to_new, p_description);

        SET p_transfer_group_id = v_group_id;

    COMMIT;
END $$

DELIMITER ;
