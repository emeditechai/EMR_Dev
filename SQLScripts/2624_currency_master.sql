-- ============================================================================
-- Migration: 2624_currency_master.sql
-- Description: Multi-currency by country (MULTI_CURRENCY_PLAN.md, phase 1 - database only, no new page)
--   1. CountryMaster: every country (198, ISO 3166 code and name) added if missing; Currency = its ISO 4217 code.
--      Existing rows keep their id and name (India stays CountryId 1).
--   2. CurrencyMaster: one currency per country, mapped by CountryId - ISO code, name, symbol, symbol position
--      (B before / A after the amount), decimal places, unit names for amounts in words (Rupees / Paise), default for
--      the country.
--   3. CompanyMaster.CountryId / CurrencyId and Branchmaster.CountryId, filled from the text Country column (the Company
--      screen saves them); vw_CompanyCurrency: a company's currency is its chosen currency of its country, else the
--      country's default (no triggers - EF Core cannot save to tables with triggers).
--   5. Branch-wise currency: Branchmaster.CurrencyId (NULL = the company's currency), vw_BranchCurrency; amounts are shown
--      in the working branch's currency and each new bill records its branch's currency (insert triggers on the bill
--      tables below - none of them is inserted through EF Core or with OUTPUT without INTO).
--   4. CurrencyCode on bill / payment headers (LabOrder, PaymentHeader, PhSale, PhSaleReturn, IpdBill, IpdBillAdjustment,
--      IpdAdvance, B2BInvoice, DoctorDisbursal, BillCancellation, BillRefund), set by a default when a row is added.
--   Re-runnable.
-- ============================================================================
SET NOCOUNT ON;
GO

-- source list ---------------------------------------------------------------------------------------------------
IF OBJECT_ID('tempdb..#c') IS NOT NULL DROP TABLE #c;
CREATE TABLE #c (Iso2 NVARCHAR(2), CountryName NVARCHAR(200), CurrencyCode CHAR(3), CurrencyName NVARCHAR(100),
                 Symbol NVARCHAR(10), DecimalPlaces TINYINT);
INSERT #c VALUES
    (N'AF', N'AFGHANISTAN', N'AFN', N'Afghan Afghani', N'؋', 2),
    (N'AL', N'ALBANIA', N'ALL', N'Albanian Lek', N'L', 2),
    (N'DZ', N'ALGERIA', N'DZD', N'Algerian Dinar', N'د.ج', 2),
    (N'AD', N'ANDORRA', N'EUR', N'Euro', N'€', 2),
    (N'AO', N'ANGOLA', N'AOA', N'Angolan Kwanza', N'Kz', 2),
    (N'AG', N'ANTIGUA AND BARBUDA', N'XCD', N'East Caribbean Dollar', N'$', 2),
    (N'AR', N'ARGENTINA', N'ARS', N'Argentine Peso', N'$', 2),
    (N'AM', N'ARMENIA', N'AMD', N'Armenian Dram', N'֏', 2),
    (N'AU', N'AUSTRALIA', N'AUD', N'Australian Dollar', N'A$', 2),
    (N'AT', N'AUSTRIA', N'EUR', N'Euro', N'€', 2),
    (N'AZ', N'AZERBAIJAN', N'AZN', N'Azerbaijani Manat', N'₼', 2),
    (N'BS', N'BAHAMAS', N'BSD', N'Bahamian Dollar', N'$', 2),
    (N'BH', N'BAHRAIN', N'BHD', N'Bahraini Dinar', N'.د.ب', 3),
    (N'BD', N'BANGLADESH', N'BDT', N'Bangladeshi Taka', N'৳', 2),
    (N'BB', N'BARBADOS', N'BBD', N'Barbadian Dollar', N'$', 2),
    (N'BY', N'BELARUS', N'BYN', N'Belarusian Ruble', N'Br', 2),
    (N'BE', N'BELGIUM', N'EUR', N'Euro', N'€', 2),
    (N'BZ', N'BELIZE', N'BZD', N'Belize Dollar', N'BZ$', 2),
    (N'BJ', N'BENIN', N'XOF', N'West African CFA Franc', N'CFA', 0),
    (N'BT', N'BHUTAN', N'BTN', N'Bhutanese Ngultrum', N'Nu.', 2),
    (N'BO', N'BOLIVIA', N'BOB', N'Bolivian Boliviano', N'Bs.', 2),
    (N'BA', N'BOSNIA AND HERZEGOVINA', N'BAM', N'Convertible Mark', N'KM', 2),
    (N'BW', N'BOTSWANA', N'BWP', N'Botswana Pula', N'P', 2),
    (N'BR', N'BRAZIL', N'BRL', N'Brazilian Real', N'R$', 2),
    (N'BN', N'BRUNEI', N'BND', N'Brunei Dollar', N'B$', 2),
    (N'BG', N'BULGARIA', N'BGN', N'Bulgarian Lev', N'лв', 2),
    (N'BF', N'BURKINA FASO', N'XOF', N'West African CFA Franc', N'CFA', 0),
    (N'BI', N'BURUNDI', N'BIF', N'Burundian Franc', N'FBu', 0),
    (N'CV', N'CABO VERDE', N'CVE', N'Cape Verdean Escudo', N'$', 2),
    (N'KH', N'CAMBODIA', N'KHR', N'Cambodian Riel', N'៛', 2),
    (N'CM', N'CAMEROON', N'XAF', N'Central African CFA Franc', N'FCFA', 0),
    (N'CA', N'CANADA', N'CAD', N'Canadian Dollar', N'C$', 2),
    (N'CF', N'CENTRAL AFRICAN REPUBLIC', N'XAF', N'Central African CFA Franc', N'FCFA', 0),
    (N'TD', N'CHAD', N'XAF', N'Central African CFA Franc', N'FCFA', 0),
    (N'CL', N'CHILE', N'CLP', N'Chilean Peso', N'$', 0),
    (N'CN', N'CHINA', N'CNY', N'Chinese Yuan', N'¥', 2),
    (N'CO', N'COLOMBIA', N'COP', N'Colombian Peso', N'$', 2),
    (N'KM', N'COMOROS', N'KMF', N'Comorian Franc', N'CF', 0),
    (N'CG', N'CONGO', N'XAF', N'Central African CFA Franc', N'FCFA', 0),
    (N'CD', N'CONGO (DEMOCRATIC REPUBLIC)', N'CDF', N'Congolese Franc', N'FC', 2),
    (N'CR', N'COSTA RICA', N'CRC', N'Costa Rican Colon', N'₡', 2),
    (N'CI', N'COTE D''IVOIRE', N'XOF', N'West African CFA Franc', N'CFA', 0),
    (N'HR', N'CROATIA', N'EUR', N'Euro', N'€', 2),
    (N'CU', N'CUBA', N'CUP', N'Cuban Peso', N'$', 2),
    (N'CY', N'CYPRUS', N'EUR', N'Euro', N'€', 2),
    (N'CZ', N'CZECHIA', N'CZK', N'Czech Koruna', N'Kč', 2),
    (N'DK', N'DENMARK', N'DKK', N'Danish Krone', N'kr', 2),
    (N'DJ', N'DJIBOUTI', N'DJF', N'Djiboutian Franc', N'Fdj', 0),
    (N'DM', N'DOMINICA', N'XCD', N'East Caribbean Dollar', N'$', 2),
    (N'DO', N'DOMINICAN REPUBLIC', N'DOP', N'Dominican Peso', N'RD$', 2),
    (N'EC', N'ECUADOR', N'USD', N'US Dollar', N'$', 2),
    (N'EG', N'EGYPT', N'EGP', N'Egyptian Pound', N'E£', 2),
    (N'SV', N'EL SALVADOR', N'USD', N'US Dollar', N'$', 2),
    (N'GQ', N'EQUATORIAL GUINEA', N'XAF', N'Central African CFA Franc', N'FCFA', 0),
    (N'ER', N'ERITREA', N'ERN', N'Eritrean Nakfa', N'Nfk', 2),
    (N'EE', N'ESTONIA', N'EUR', N'Euro', N'€', 2),
    (N'SZ', N'ESWATINI', N'SZL', N'Swazi Lilangeni', N'E', 2),
    (N'ET', N'ETHIOPIA', N'ETB', N'Ethiopian Birr', N'Br', 2),
    (N'FJ', N'FIJI', N'FJD', N'Fijian Dollar', N'FJ$', 2),
    (N'FI', N'FINLAND', N'EUR', N'Euro', N'€', 2),
    (N'FR', N'FRANCE', N'EUR', N'Euro', N'€', 2),
    (N'GA', N'GABON', N'XAF', N'Central African CFA Franc', N'FCFA', 0),
    (N'GM', N'GAMBIA', N'GMD', N'Gambian Dalasi', N'D', 2),
    (N'GE', N'GEORGIA', N'GEL', N'Georgian Lari', N'₾', 2),
    (N'DE', N'GERMANY', N'EUR', N'Euro', N'€', 2),
    (N'GH', N'GHANA', N'GHS', N'Ghanaian Cedi', N'₵', 2),
    (N'GR', N'GREECE', N'EUR', N'Euro', N'€', 2),
    (N'GD', N'GRENADA', N'XCD', N'East Caribbean Dollar', N'$', 2),
    (N'GT', N'GUATEMALA', N'GTQ', N'Guatemalan Quetzal', N'Q', 2),
    (N'GN', N'GUINEA', N'GNF', N'Guinean Franc', N'FG', 0),
    (N'GW', N'GUINEA-BISSAU', N'XOF', N'West African CFA Franc', N'CFA', 0),
    (N'GY', N'GUYANA', N'GYD', N'Guyanese Dollar', N'G$', 2),
    (N'HT', N'HAITI', N'HTG', N'Haitian Gourde', N'G', 2),
    (N'HN', N'HONDURAS', N'HNL', N'Honduran Lempira', N'L', 2),
    (N'HK', N'HONG KONG', N'HKD', N'Hong Kong Dollar', N'HK$', 2),
    (N'HU', N'HUNGARY', N'HUF', N'Hungarian Forint', N'Ft', 2),
    (N'IS', N'ICELAND', N'ISK', N'Icelandic Krona', N'kr', 0),
    (N'IN', N'INDIA', N'INR', N'Indian Rupee', N'₹', 2),
    (N'ID', N'INDONESIA', N'IDR', N'Indonesian Rupiah', N'Rp', 2),
    (N'IR', N'IRAN', N'IRR', N'Iranian Rial', N'﷼', 2),
    (N'IQ', N'IRAQ', N'IQD', N'Iraqi Dinar', N'ع.د', 3),
    (N'IE', N'IRELAND', N'EUR', N'Euro', N'€', 2),
    (N'IL', N'ISRAEL', N'ILS', N'Israeli New Shekel', N'₪', 2),
    (N'IT', N'ITALY', N'EUR', N'Euro', N'€', 2),
    (N'JM', N'JAMAICA', N'JMD', N'Jamaican Dollar', N'J$', 2),
    (N'JP', N'JAPAN', N'JPY', N'Japanese Yen', N'¥', 0),
    (N'JO', N'JORDAN', N'JOD', N'Jordanian Dinar', N'د.ا', 3),
    (N'KZ', N'KAZAKHSTAN', N'KZT', N'Kazakhstani Tenge', N'₸', 2),
    (N'KE', N'KENYA', N'KES', N'Kenyan Shilling', N'KSh', 2),
    (N'KI', N'KIRIBATI', N'AUD', N'Australian Dollar', N'A$', 2),
    (N'KP', N'KOREA (NORTH)', N'KPW', N'North Korean Won', N'₩', 2),
    (N'KR', N'KOREA (SOUTH)', N'KRW', N'South Korean Won', N'₩', 0),
    (N'KW', N'KUWAIT', N'KWD', N'Kuwaiti Dinar', N'د.ك', 3),
    (N'KG', N'KYRGYZSTAN', N'KGS', N'Kyrgyzstani Som', N'с', 2),
    (N'LA', N'LAOS', N'LAK', N'Lao Kip', N'₭', 2),
    (N'LV', N'LATVIA', N'EUR', N'Euro', N'€', 2),
    (N'LB', N'LEBANON', N'LBP', N'Lebanese Pound', N'ل.ل', 2),
    (N'LS', N'LESOTHO', N'LSL', N'Lesotho Loti', N'L', 2),
    (N'LR', N'LIBERIA', N'LRD', N'Liberian Dollar', N'L$', 2),
    (N'LY', N'LIBYA', N'LYD', N'Libyan Dinar', N'ل.د', 3),
    (N'LI', N'LIECHTENSTEIN', N'CHF', N'Swiss Franc', N'CHF', 2),
    (N'LT', N'LITHUANIA', N'EUR', N'Euro', N'€', 2),
    (N'LU', N'LUXEMBOURG', N'EUR', N'Euro', N'€', 2),
    (N'MO', N'MACAO', N'MOP', N'Macanese Pataca', N'MOP$', 2),
    (N'MG', N'MADAGASCAR', N'MGA', N'Malagasy Ariary', N'Ar', 2),
    (N'MW', N'MALAWI', N'MWK', N'Malawian Kwacha', N'MK', 2),
    (N'MY', N'MALAYSIA', N'MYR', N'Malaysian Ringgit', N'RM', 2),
    (N'MV', N'MALDIVES', N'MVR', N'Maldivian Rufiyaa', N'Rf', 2),
    (N'ML', N'MALI', N'XOF', N'West African CFA Franc', N'CFA', 0),
    (N'MT', N'MALTA', N'EUR', N'Euro', N'€', 2),
    (N'MH', N'MARSHALL ISLANDS', N'USD', N'US Dollar', N'$', 2),
    (N'MR', N'MAURITANIA', N'MRU', N'Mauritanian Ouguiya', N'UM', 2),
    (N'MU', N'MAURITIUS', N'MUR', N'Mauritian Rupee', N'₨', 2),
    (N'MX', N'MEXICO', N'MXN', N'Mexican Peso', N'$', 2),
    (N'FM', N'MICRONESIA', N'USD', N'US Dollar', N'$', 2),
    (N'MD', N'MOLDOVA', N'MDL', N'Moldovan Leu', N'L', 2),
    (N'MC', N'MONACO', N'EUR', N'Euro', N'€', 2),
    (N'MN', N'MONGOLIA', N'MNT', N'Mongolian Tugrik', N'₮', 2),
    (N'ME', N'MONTENEGRO', N'EUR', N'Euro', N'€', 2),
    (N'MA', N'MOROCCO', N'MAD', N'Moroccan Dirham', N'د.م.', 2),
    (N'MZ', N'MOZAMBIQUE', N'MZN', N'Mozambican Metical', N'MT', 2),
    (N'MM', N'MYANMAR', N'MMK', N'Myanmar Kyat', N'K', 2),
    (N'NA', N'NAMIBIA', N'NAD', N'Namibian Dollar', N'N$', 2),
    (N'NR', N'NAURU', N'AUD', N'Australian Dollar', N'A$', 2),
    (N'NP', N'NEPAL', N'NPR', N'Nepalese Rupee', N'रू', 2),
    (N'NL', N'NETHERLANDS', N'EUR', N'Euro', N'€', 2),
    (N'NZ', N'NEW ZEALAND', N'NZD', N'New Zealand Dollar', N'NZ$', 2),
    (N'NI', N'NICARAGUA', N'NIO', N'Nicaraguan Cordoba', N'C$', 2),
    (N'NE', N'NIGER', N'XOF', N'West African CFA Franc', N'CFA', 0),
    (N'NG', N'NIGERIA', N'NGN', N'Nigerian Naira', N'₦', 2),
    (N'MK', N'NORTH MACEDONIA', N'MKD', N'Macedonian Denar', N'ден', 2),
    (N'NO', N'NORWAY', N'NOK', N'Norwegian Krone', N'kr', 2),
    (N'OM', N'OMAN', N'OMR', N'Omani Rial', N'ر.ع.', 3),
    (N'PK', N'PAKISTAN', N'PKR', N'Pakistani Rupee', N'₨', 2),
    (N'PW', N'PALAU', N'USD', N'US Dollar', N'$', 2),
    (N'PS', N'PALESTINE', N'ILS', N'Israeli New Shekel', N'₪', 2),
    (N'PA', N'PANAMA', N'PAB', N'Panamanian Balboa', N'B/.', 2),
    (N'PG', N'PAPUA NEW GUINEA', N'PGK', N'Papua New Guinean Kina', N'K', 2),
    (N'PY', N'PARAGUAY', N'PYG', N'Paraguayan Guarani', N'₲', 0),
    (N'PE', N'PERU', N'PEN', N'Peruvian Sol', N'S/', 2),
    (N'PH', N'PHILIPPINES', N'PHP', N'Philippine Peso', N'₱', 2),
    (N'PL', N'POLAND', N'PLN', N'Polish Zloty', N'zł', 2),
    (N'PT', N'PORTUGAL', N'EUR', N'Euro', N'€', 2),
    (N'QA', N'QATAR', N'QAR', N'Qatari Riyal', N'ر.ق', 2),
    (N'RO', N'ROMANIA', N'RON', N'Romanian Leu', N'lei', 2),
    (N'RU', N'RUSSIA', N'RUB', N'Russian Ruble', N'₽', 2),
    (N'RW', N'RWANDA', N'RWF', N'Rwandan Franc', N'FRw', 0),
    (N'KN', N'SAINT KITTS AND NEVIS', N'XCD', N'East Caribbean Dollar', N'$', 2),
    (N'LC', N'SAINT LUCIA', N'XCD', N'East Caribbean Dollar', N'$', 2),
    (N'VC', N'SAINT VINCENT AND THE GRENADINES', N'XCD', N'East Caribbean Dollar', N'$', 2),
    (N'WS', N'SAMOA', N'WST', N'Samoan Tala', N'T', 2),
    (N'SM', N'SAN MARINO', N'EUR', N'Euro', N'€', 2),
    (N'ST', N'SAO TOME AND PRINCIPE', N'STN', N'Sao Tome and Principe Dobra', N'Db', 2),
    (N'SA', N'SAUDI ARABIA', N'SAR', N'Saudi Riyal', N'ر.س', 2),
    (N'SN', N'SENEGAL', N'XOF', N'West African CFA Franc', N'CFA', 0),
    (N'RS', N'SERBIA', N'RSD', N'Serbian Dinar', N'дин.', 2),
    (N'SC', N'SEYCHELLES', N'SCR', N'Seychellois Rupee', N'₨', 2),
    (N'SL', N'SIERRA LEONE', N'SLE', N'Sierra Leonean Leone', N'Le', 2),
    (N'SG', N'SINGAPORE', N'SGD', N'Singapore Dollar', N'S$', 2),
    (N'SK', N'SLOVAKIA', N'EUR', N'Euro', N'€', 2),
    (N'SI', N'SLOVENIA', N'EUR', N'Euro', N'€', 2),
    (N'SB', N'SOLOMON ISLANDS', N'SBD', N'Solomon Islands Dollar', N'SI$', 2),
    (N'SO', N'SOMALIA', N'SOS', N'Somali Shilling', N'Sh', 2),
    (N'ZA', N'SOUTH AFRICA', N'ZAR', N'South African Rand', N'R', 2),
    (N'SS', N'SOUTH SUDAN', N'SSP', N'South Sudanese Pound', N'£', 2),
    (N'ES', N'SPAIN', N'EUR', N'Euro', N'€', 2),
    (N'LK', N'SRI LANKA', N'LKR', N'Sri Lankan Rupee', N'Rs', 2),
    (N'SD', N'SUDAN', N'SDG', N'Sudanese Pound', N'ج.س.', 2),
    (N'SR', N'SURINAME', N'SRD', N'Surinamese Dollar', N'$', 2),
    (N'SE', N'SWEDEN', N'SEK', N'Swedish Krona', N'kr', 2),
    (N'CH', N'SWITZERLAND', N'CHF', N'Swiss Franc', N'CHF', 2),
    (N'SY', N'SYRIA', N'SYP', N'Syrian Pound', N'£S', 2),
    (N'TW', N'TAIWAN', N'TWD', N'New Taiwan Dollar', N'NT$', 2),
    (N'TJ', N'TAJIKISTAN', N'TJS', N'Tajikistani Somoni', N'SM', 2),
    (N'TZ', N'TANZANIA', N'TZS', N'Tanzanian Shilling', N'TSh', 2),
    (N'TH', N'THAILAND', N'THB', N'Thai Baht', N'฿', 2),
    (N'TL', N'TIMOR-LESTE', N'USD', N'US Dollar', N'$', 2),
    (N'TG', N'TOGO', N'XOF', N'West African CFA Franc', N'CFA', 0),
    (N'TO', N'TONGA', N'TOP', N'Tongan Pa''anga', N'T$', 2),
    (N'TT', N'TRINIDAD AND TOBAGO', N'TTD', N'Trinidad and Tobago Dollar', N'TT$', 2),
    (N'TN', N'TUNISIA', N'TND', N'Tunisian Dinar', N'د.ت', 3),
    (N'TR', N'TURKIYE', N'TRY', N'Turkish Lira', N'₺', 2),
    (N'TM', N'TURKMENISTAN', N'TMT', N'Turkmenistani Manat', N'm', 2),
    (N'TV', N'TUVALU', N'AUD', N'Australian Dollar', N'A$', 2),
    (N'UG', N'UGANDA', N'UGX', N'Ugandan Shilling', N'USh', 0),
    (N'UA', N'UKRAINE', N'UAH', N'Ukrainian Hryvnia', N'₴', 2),
    (N'AE', N'UNITED ARAB EMIRATES', N'AED', N'UAE Dirham', N'د.إ', 2),
    (N'GB', N'UNITED KINGDOM', N'GBP', N'Pound Sterling', N'£', 2),
    (N'US', N'UNITED STATES', N'USD', N'US Dollar', N'$', 2),
    (N'UY', N'URUGUAY', N'UYU', N'Uruguayan Peso', N'$U', 2),
    (N'UZ', N'UZBEKISTAN', N'UZS', N'Uzbekistani Som', N'soʻm', 2),
    (N'VU', N'VANUATU', N'VUV', N'Vanuatu Vatu', N'VT', 0),
    (N'VA', N'VATICAN CITY', N'EUR', N'Euro', N'€', 2),
    (N'VE', N'VENEZUELA', N'VES', N'Venezuelan Bolivar', N'Bs.S', 2),
    (N'VN', N'VIETNAM', N'VND', N'Vietnamese Dong', N'₫', 0),
    (N'YE', N'YEMEN', N'YER', N'Yemeni Rial', N'﷼', 2),
    (N'ZM', N'ZAMBIA', N'ZMW', N'Zambian Kwacha', N'ZK', 2),
    (N'ZW', N'ZIMBABWE', N'ZWG', N'Zimbabwe Gold', N'ZiG', 2);

-- 1. countries ---------------------------------------------------------------------------------------------------
INSERT dbo.CountryMaster (CountryCode, CountryName, Currency, IsActive, CreatedDate)
SELECT c.Iso2, c.CountryName, c.CurrencyCode, 1, GETDATE()
FROM #c c
WHERE NOT EXISTS (SELECT 1 FROM dbo.CountryMaster m WHERE m.CountryCode = c.Iso2)
  AND NOT EXISTS (SELECT 1 FROM dbo.CountryMaster m WHERE UPPER(m.CountryName) = c.CountryName);

UPDATE m SET Currency = c.CurrencyCode
FROM dbo.CountryMaster m JOIN #c c ON c.Iso2 = m.CountryCode
WHERE ISNULL(m.Currency, '') = '';

-- 2. currency master ---------------------------------------------------------------------------------------------
IF OBJECT_ID(N'dbo.CurrencyMaster', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.CurrencyMaster
    (
        CurrencyId          INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_CurrencyMaster PRIMARY KEY,
        CountryId           INT            NOT NULL CONSTRAINT FK_CurrencyMaster_Country REFERENCES dbo.CountryMaster (CountryId),
        CurrencyCode        CHAR(3)        NOT NULL,              -- ISO 4217
        CurrencyName        NVARCHAR(100)  NOT NULL,
        Symbol              NVARCHAR(10)   NOT NULL,
        DecimalPlaces       TINYINT        NOT NULL CONSTRAINT DF_CurrencyMaster_Decimals DEFAULT (2),
        IsDefaultForCountry BIT            NOT NULL CONSTRAINT DF_CurrencyMaster_IsDefault DEFAULT (1),
        IsActive            BIT            NOT NULL CONSTRAINT DF_CurrencyMaster_IsActive DEFAULT (1),
        CreatedBy           INT            NULL,
        CreatedDate         DATETIME       NOT NULL CONSTRAINT DF_CurrencyMaster_CreatedDate DEFAULT (GETDATE()),
        ModifiedBy          INT            NULL,
        ModifiedDate        DATETIME       NULL,
        CONSTRAINT UQ_CurrencyMaster_Country_Code UNIQUE (CountryId, CurrencyCode)
    );
    CREATE UNIQUE INDEX UX_CurrencyMaster_DefaultPerCountry ON dbo.CurrencyMaster (CountryId) WHERE IsDefaultForCountry = 1;
    CREATE INDEX IX_CurrencyMaster_Code ON dbo.CurrencyMaster (CurrencyCode);
END
GO

IF COL_LENGTH('dbo.CurrencyMaster', 'SymbolPosition') IS NULL
    ALTER TABLE dbo.CurrencyMaster ADD SymbolPosition CHAR(1) NOT NULL
        CONSTRAINT DF_CurrencyMaster_SymbolPosition DEFAULT ('B')
        CONSTRAINT CK_CurrencyMaster_SymbolPosition CHECK (SymbolPosition IN ('B', 'A'));
GO

IF COL_LENGTH('dbo.CurrencyMaster', 'MajorUnitName') IS NULL
    ALTER TABLE dbo.CurrencyMaster ADD MajorUnitName NVARCHAR(30) NULL, MinorUnitName NVARCHAR(30) NULL;
GO

-- the list again (a GO ended the batch above)
IF OBJECT_ID('tempdb..#c') IS NULL
    THROW 50000, 'Run the whole script in one go (the country list is a temporary table).', 1;

INSERT dbo.CurrencyMaster (CountryId, CurrencyCode, CurrencyName, Symbol, DecimalPlaces, IsDefaultForCountry, IsActive)
SELECT m.CountryId, c.CurrencyCode, c.CurrencyName, c.Symbol, c.DecimalPlaces, 1, 1
FROM #c c
JOIN dbo.CountryMaster m ON m.CountryCode = c.Iso2
WHERE NOT EXISTS (SELECT 1 FROM dbo.CurrencyMaster x WHERE x.CountryId = m.CountryId);

-- symbol written after the amount ("1.234 ₫", "100 Kč", "50 kr", "10 zł", "د.إ" Arabic-script symbols stay before)
UPDATE dbo.CurrencyMaster SET SymbolPosition = 'A'
WHERE CurrencyCode IN ('VND', 'CZK', 'DKK', 'NOK', 'SEK', 'ISK', 'PLN', 'HUF', 'RON', 'BGN', 'RSD', 'MKD', 'BAM',
                       'BYN', 'UAH', 'RUB', 'KZT', 'XOF', 'XAF', 'KMF', 'MGA', 'CHF')
  AND SymbolPosition = 'B';

-- unit names for amounts in words ("Rupees One Hundred and Fifty Paise Only"); others use the currency name
UPDATE x SET MajorUnitName = u.Major, MinorUnitName = u.Minor
FROM dbo.CurrencyMaster x
JOIN (VALUES ('INR', N'Rupees', N'Paise'), ('NPR', N'Rupees', N'Paisa'), ('PKR', N'Rupees', N'Paisa'), ('LKR', N'Rupees', N'Cents'),
             ('MUR', N'Rupees', N'Cents'), ('SCR', N'Rupees', N'Cents'), ('BDT', N'Taka', N'Poisha'), ('BTN', N'Ngultrum', N'Chhertum'),
             ('USD', N'Dollars', N'Cents'), ('AUD', N'Dollars', N'Cents'), ('CAD', N'Dollars', N'Cents'), ('SGD', N'Dollars', N'Cents'),
             ('NZD', N'Dollars', N'Cents'), ('HKD', N'Dollars', N'Cents'), ('EUR', N'Euros', N'Cents'), ('GBP', N'Pounds', N'Pence'),
             ('AED', N'Dirhams', N'Fils'), ('SAR', N'Riyals', N'Halalas'), ('QAR', N'Riyals', N'Dirhams'), ('OMR', N'Rials', N'Baisa'),
             ('KWD', N'Dinars', N'Fils'), ('BHD', N'Dinars', N'Fils'), ('JOD', N'Dinars', N'Fils'), ('MYR', N'Ringgit', N'Sen'),
             ('ZAR', N'Rand', N'Cents'), ('KES', N'Shillings', N'Cents'), ('NGN', N'Naira', N'Kobo'), ('JPY', N'Yen', NULL),
             ('CHF', N'Francs', N'Centimes'), ('CNY', N'Yuan', N'Fen'), ('PHP', N'Pesos', N'Centavos'), ('THB', N'Baht', N'Satang'),
             ('IDR', N'Rupiah', N'Sen'), ('MVR', N'Rufiyaa', N'Laari'), ('AFN', N'Afghanis', N'Puls'), ('EGP', N'Pounds', N'Piastres')
     ) u (Code, Major, Minor) ON u.Code = x.CurrencyCode
WHERE x.MajorUnitName IS NULL;

-- 3. company / branch country and currency -----------------------------------------------------------------------
IF COL_LENGTH('dbo.CompanyMaster', 'CountryId') IS NULL
    ALTER TABLE dbo.CompanyMaster ADD CountryId INT NULL CONSTRAINT FK_CompanyMaster_Country REFERENCES dbo.CountryMaster (CountryId);
IF COL_LENGTH('dbo.CompanyMaster', 'CurrencyId') IS NULL
    ALTER TABLE dbo.CompanyMaster ADD CurrencyId INT NULL CONSTRAINT FK_CompanyMaster_Currency REFERENCES dbo.CurrencyMaster (CurrencyId);
IF COL_LENGTH('dbo.Branchmaster', 'CountryId') IS NULL
    ALTER TABLE dbo.Branchmaster ADD CountryId INT NULL CONSTRAINT FK_Branchmaster_Country REFERENCES dbo.CountryMaster (CountryId);
IF COL_LENGTH('dbo.Branchmaster', 'CurrencyId') IS NULL
    ALTER TABLE dbo.Branchmaster ADD CurrencyId INT NULL CONSTRAINT FK_Branchmaster_Currency REFERENCES dbo.CurrencyMaster (CurrencyId);
GO

-- the text Country ("India", "INDIA", "IN") -> CountryId; then the company's currency from its country
UPDATE co SET CountryId = m.CountryId
FROM dbo.CompanyMaster co
JOIN dbo.CountryMaster m ON UPPER(LTRIM(RTRIM(co.Country))) IN (UPPER(m.CountryName), UPPER(m.CountryCode))
WHERE co.CountryId IS NULL;

UPDATE b SET CountryId = m.CountryId
FROM dbo.Branchmaster b
JOIN dbo.CountryMaster m ON UPPER(LTRIM(RTRIM(b.Country))) IN (UPPER(m.CountryName), UPPER(m.CountryCode))
WHERE b.CountryId IS NULL;

UPDATE b SET CountryId = co.CountryId                     -- a branch without a country: its company's
FROM dbo.Branchmaster b JOIN dbo.CompanyMaster co ON co.CompanyId = b.CompanyId
WHERE b.CountryId IS NULL AND co.CountryId IS NOT NULL;

UPDATE co SET CurrencyId = cur.CurrencyId
FROM dbo.CompanyMaster co
JOIN dbo.CurrencyMaster cur ON cur.CountryId = co.CountryId AND cur.IsDefaultForCountry = 1 AND cur.IsActive = 1
WHERE co.CurrencyId IS NULL;
GO

-- no triggers on CompanyMaster / Branchmaster: EF Core and OUTPUT clauses cannot write to tables with triggers. The view
-- below works out the country from the saved text and the right currency; the Company screen saves CountryId / CurrencyId.
IF OBJECT_ID(N'dbo.trg_CompanyMaster_DefaultCurrency', N'TR') IS NOT NULL DROP TRIGGER dbo.trg_CompanyMaster_DefaultCurrency;
IF OBJECT_ID(N'dbo.trg_Branchmaster_CountryId', N'TR') IS NOT NULL DROP TRIGGER dbo.trg_Branchmaster_CountryId;
GO

-- the company's currency: its chosen currency when it is one of its country's, else the country's default; the country is
-- CountryId, else the one whose name / code is the saved Country text; INR when nothing is set up
CREATE OR ALTER VIEW dbo.vw_CompanyCurrency
AS
SELECT co.CompanyId, ctry.CountryId, ctry.CountryCode, ctry.CountryName,
       cur.CurrencyId, cur.CurrencyCode, cur.CurrencyName, cur.Symbol, cur.SymbolPosition, cur.DecimalPlaces,
       cur.MajorUnitName, cur.MinorUnitName
FROM dbo.CompanyMaster co
OUTER APPLY (SELECT TOP 1 m.CountryId, m.CountryCode, m.CountryName FROM dbo.CountryMaster m
             WHERE m.CountryId = co.CountryId
                OR (co.CountryId IS NULL AND UPPER(LTRIM(RTRIM(co.Country))) IN (UPPER(m.CountryName), UPPER(m.CountryCode)))
             ORDER BY CASE WHEN m.CountryId = co.CountryId THEN 0 ELSE 1 END) ctry
OUTER APPLY (SELECT TOP 1 x.* FROM dbo.CurrencyMaster x
             WHERE x.IsActive = 1
               AND ((x.CurrencyId = co.CurrencyId AND x.CountryId = ctry.CountryId)
                 OR (x.CountryId = ctry.CountryId AND x.IsDefaultForCountry = 1)
                 OR (ctry.CountryId IS NULL AND x.CurrencyCode = 'INR'))
             ORDER BY CASE WHEN x.CurrencyId = co.CurrencyId THEN 0 WHEN x.IsDefaultForCountry = 1 AND x.CountryId = ctry.CountryId THEN 1 ELSE 2 END) cur;
GO

-- 4. bill history: each bill / payment keeps the currency it was made in (old rows stay NULL = the company's currency).
--    A DEFAULT (not a trigger) so EF Core and OUTPUT clauses keep working: the first company's currency (one database =
--    one client).
-- created once: the column defaults use it, so it cannot be altered afterwards (it reads the view, which can change)
IF OBJECT_ID(N'dbo.ufn_DefaultCurrencyCode', N'FN') IS NULL
    EXEC (N'CREATE FUNCTION dbo.ufn_DefaultCurrencyCode ()
RETURNS CHAR(3)
AS
BEGIN
    RETURN ISNULL((SELECT TOP 1 CurrencyCode FROM dbo.vw_CompanyCurrency WHERE CurrencyCode IS NOT NULL ORDER BY CompanyId), ''INR'');
END');
GO

DECLARE @t SYSNAME, @sql NVARCHAR(MAX);
DECLARE tbls CURSOR LOCAL FAST_FORWARD FOR
    SELECT v.t FROM (VALUES ('LabOrder'), ('PaymentHeader'), ('PhSale'), ('PhSaleReturn'), ('IpdBill'), ('IpdBillAdjustment'),
                            ('IpdAdvance'), ('B2BInvoice'), ('DoctorDisbursal'), ('BillCancellation'), ('BillRefund')) v (t)
    WHERE OBJECT_ID(N'dbo.' + v.t, N'U') IS NOT NULL AND COL_LENGTH(N'dbo.' + v.t, 'CurrencyCode') IS NULL;
OPEN tbls;
FETCH NEXT FROM tbls INTO @t;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'ALTER TABLE dbo.' + QUOTENAME(@t) + N' ADD CurrencyCode CHAR(3) NULL CONSTRAINT ' + QUOTENAME(N'DF_' + @t + N'_CurrencyCode')
             + N' DEFAULT (dbo.ufn_DefaultCurrencyCode());';
    EXEC sys.sp_executesql @sql;
    FETCH NEXT FROM tbls INTO @t;
END
CLOSE tbls; DEALLOCATE tbls;
GO

-- 5. branch-wise currency: the branch's own currency when set, else its company's ---------------------------------
CREATE OR ALTER VIEW dbo.vw_BranchCurrency
AS
SELECT b.BranchID AS BranchId, b.CompanyId,
       COALESCE(own.CurrencyId, cc.CurrencyId) AS CurrencyId,
       COALESCE(own.CurrencyCode, cc.CurrencyCode) AS CurrencyCode,
       COALESCE(own.CurrencyName, cc.CurrencyName) AS CurrencyName,
       COALESCE(own.Symbol, cc.Symbol) AS Symbol,
       COALESCE(own.SymbolPosition, cc.SymbolPosition) AS SymbolPosition,
       COALESCE(own.DecimalPlaces, cc.DecimalPlaces) AS DecimalPlaces,
       COALESCE(own.MajorUnitName, cc.MajorUnitName) AS MajorUnitName,
       CASE WHEN own.CurrencyId IS NOT NULL THEN own.MinorUnitName ELSE cc.MinorUnitName END AS MinorUnitName,
       CAST(CASE WHEN own.CurrencyId IS NOT NULL THEN 1 ELSE 0 END AS BIT) AS IsBranchCurrency
FROM dbo.Branchmaster b
LEFT JOIN dbo.CurrencyMaster own ON own.CurrencyId = b.CurrencyId AND own.IsActive = 1
LEFT JOIN dbo.vw_CompanyCurrency cc ON cc.CompanyId = b.CompanyId;
GO

-- each new bill / payment records the currency of its branch (cancellations / refunds: the original bill's currency)
DECLARE @t SYSNAME, @pk SYSNAME, @src NVARCHAR(MAX), @sql NVARCHAR(MAX);
DECLARE trg CURSOR LOCAL FAST_FORWARD FOR
    SELECT v.t, v.pk, v.src FROM (VALUES
        ('LabOrder', 'LabOrderId', N'i.BranchId'),
        ('PaymentHeader', 'PaymentHeaderId', N'i.BranchId'),
        ('PhSale', 'SaleId', N'i.BranchId'),
        ('PhSaleReturn', 'ReturnId', N'i.BranchId'),
        ('IpdBill', 'BillId', N'i.BranchId'),
        ('IpdBillAdjustment', 'AdjId', N'i.BranchId'),
        ('B2BInvoice', 'InvoiceId', N'i.BranchId'),
        ('DoctorDisbursal', 'DisbursalId', N'i.BranchId'),
        ('IpdAdvance', 'AdvanceId', N'(SELECT a.BranchId FROM dbo.IpdAdmission a WHERE a.AdmissionId = i.AdmissionId)')
    ) v (t, pk, src)
    WHERE OBJECT_ID(N'dbo.' + v.t, N'U') IS NOT NULL;
OPEN trg;
FETCH NEXT FROM trg INTO @t, @pk, @src;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'CREATE OR ALTER TRIGGER dbo.' + QUOTENAME(N'trg_' + @t + N'_CurrencyCode') + N' ON dbo.' + QUOTENAME(@t) + N'
AFTER INSERT
AS
BEGIN
    -- SQLScripts/2624: the bill keeps the currency of its branch (branch currency, else the company''s)
    SET NOCOUNT ON;
    UPDATE t SET CurrencyCode = bc.CurrencyCode
    FROM dbo.' + QUOTENAME(@t) + N' t
    JOIN inserted i ON i.' + QUOTENAME(@pk) + N' = t.' + QUOTENAME(@pk) + N'
    JOIN dbo.vw_BranchCurrency bc ON bc.BranchId = ' + @src + N'
    WHERE bc.CurrencyCode IS NOT NULL AND ISNULL(t.CurrencyCode, '''') <> bc.CurrencyCode;
END';
    EXEC sys.sp_executesql @sql;
    FETCH NEXT FROM trg INTO @t, @pk, @src;
END
CLOSE trg; DEALLOCATE trg;
GO

-- a cancellation / refund is in the currency of the bill it belongs to
DECLARE @t SYSNAME, @pk SYSNAME, @sql NVARCHAR(MAX);
DECLARE trg CURSOR LOCAL FAST_FORWARD FOR
    SELECT v.t, v.pk FROM (VALUES ('BillCancellation', 'CancellationId'), ('BillRefund', 'RefundId')) v (t, pk)
    WHERE OBJECT_ID(N'dbo.' + v.t, N'U') IS NOT NULL;
OPEN trg;
FETCH NEXT FROM trg INTO @t, @pk;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'CREATE OR ALTER TRIGGER dbo.' + QUOTENAME(N'trg_' + @t + N'_CurrencyCode') + N' ON dbo.' + QUOTENAME(@t) + N'
AFTER INSERT
AS
BEGIN
    -- SQLScripts/2624: the currency of the bill this row belongs to (its payment, else the LAB order)
    SET NOCOUNT ON;
    UPDATE t SET CurrencyCode = src.CurrencyCode
    FROM dbo.' + QUOTENAME(@t) + N' t
    JOIN inserted i ON i.' + QUOTENAME(@pk) + N' = t.' + QUOTENAME(@pk) + N'
    CROSS APPLY (SELECT TOP 1 x.CurrencyCode FROM (
                     SELECT ph.CurrencyCode, 0 AS o FROM dbo.PaymentHeader ph
                     WHERE ph.ModuleCode = i.ModuleCode AND ph.ModuleRefId = i.ModuleRefId AND ph.CurrencyCode IS NOT NULL
                     UNION ALL
                     SELECT lo.CurrencyCode, 1 FROM dbo.LabOrder lo
                     WHERE i.ModuleCode = ''LAB'' AND lo.LabOrderId = i.ModuleRefId AND lo.CurrencyCode IS NOT NULL) x
                 ORDER BY x.o) src
    WHERE ISNULL(t.CurrencyCode, '''') <> src.CurrencyCode;
END';
    EXEC sys.sp_executesql @sql;
    FETCH NEXT FROM trg INTO @t, @pk;
END
CLOSE trg; DEALLOCATE trg;
GO

PRINT '2624: countries, CurrencyMaster and company / branch currency ready.';
GO
