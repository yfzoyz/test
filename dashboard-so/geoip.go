package geoip

import (
	_ "embed"
	"errors"
	"net"
	"strings"
	"sync"

	maxminddb "github.com/oschwald/maxminddb-golang"
)

//go:embed geoip.db
var db []byte

var (
	dbOnce = sync.OnceValues(func() (*maxminddb.Reader, error) {
		db, err := maxminddb.FromBytes(db)
		if err != nil {
			return nil, err
		}
		return db, nil
	})
)

// IPInfo is the flat schema of IPinfo's free country.mmdb, which upstream
// embeds at release time using a token.
type IPInfo struct {
	Country       string `maxminddb:"country"`
	CountryName   string `maxminddb:"country_name"`
	Continent     string `maxminddb:"continent"`
	ContinentName string `maxminddb:"continent_name"`
}

// geoLite is the nested schema of MaxMind GeoLite2-Country.mmdb, used as
// the no-token fallback database in this build.
type geoLite struct {
	Country struct {
		ISOCode string `maxminddb:"iso_code"`
	} `maxminddb:"country"`
	RegisteredCountry struct {
		ISOCode string `maxminddb:"iso_code"`
	} `maxminddb:"registered_country"`
	Continent struct {
		Code string `maxminddb:"code"`
	} `maxminddb:"continent"`
}

func Lookup(ip net.IP) (string, error) {
	db, err := dbOnce()
	if err != nil {
		return "", err
	}

	var flat IPInfo
	if err := db.Lookup(ip, &flat); err == nil {
		if len(flat.Country) == 2 {
			return strings.ToLower(flat.Country), nil
		}
		if len(flat.Continent) == 2 {
			return strings.ToLower(flat.Continent), nil
		}
	}

	var nested geoLite
	if err := db.Lookup(ip, &nested); err != nil {
		return "", err
	}
	if len(nested.Country.ISOCode) == 2 {
		return strings.ToLower(nested.Country.ISOCode), nil
	}
	if len(nested.RegisteredCountry.ISOCode) == 2 {
		return strings.ToLower(nested.RegisteredCountry.ISOCode), nil
	}
	if len(nested.Continent.Code) == 2 {
		return strings.ToLower(nested.Continent.Code), nil
	}

	return "", errors.New("IP not found")
}
